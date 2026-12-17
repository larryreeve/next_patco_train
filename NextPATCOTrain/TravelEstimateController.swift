import Observation
import CoreLocation
import MapKit

/// Owns asynchronous estimates; the context is read again after awaiting to reject obsolete results.
@MainActor @Observable
final class TravelEstimateController {
    struct RouteEstimate {
        let expectedTravelTime: TimeInterval
        let distance: CLLocationDistance
    }

    // UserDefaults is thread-safe; the remaining stored value is an immutable URL copy.
    struct Cache: @unchecked Sendable {
        var defaults: UserDefaults? = nil
        var directory: URL? = nil

        func estimate(mode: SharedTravelTimeEstimateCache.Mode, origin: Station,
                      currentLocation: CLLocation, now: Date) -> SharedTravelTimeEstimateCache.Estimate? {
            SharedTravelTimeEstimateCache.estimate(mode: mode, origin: origin,
                currentLocation: currentLocation, now: now, defaults: defaults)
        }

        func save(mode: SharedTravelTimeEstimateCache.Mode, origin: Station, currentLocation: CLLocation,
                  minutes: Int, fetchedAt: Date, routeDistanceMeters: Double? = nil, requestStartedAt: Date) async {
            _ = await SharedStorageExecutor.run {
                SharedTravelTimeEstimateCache.save(mode: mode, origin: origin, currentLocation: currentLocation,
                minutes: minutes, fetchedAt: fetchedAt, routeDistanceMeters: routeDistanceMeters,
                requestStartedAt: requestStartedAt, defaults: self.defaults, directory: self.directory)
            }
        }

        func clear(mode: SharedTravelTimeEstimateCache.Mode, ifNotNewerThan: Date? = nil, originId: Station.ID? = nil) async {
            _ = await SharedStorageExecutor.run {
                SharedTravelTimeEstimateCache.clear(mode: mode, ifNotNewerThan: ifNotNewerThan,
                    originId: originId, defaults: self.defaults, directory: self.directory)
            }
        }
    }

    struct Context {
        var isActive: Bool
        var isViewingToday: Bool
        var originId: Station.ID?
        var routeRevision: Int?
        var location: CLLocation?
        var authorization: CLAuthorizationStatus
    }

    var driveTimeEstimate: TravelTimeEstimate?
    var walkingTimeEstimate: TravelTimeEstimate?
    private(set) var walkingEstimateInFlight = false
    private(set) var drivingEstimateInFlight = false
    @ObservationIgnored private var walkingEstimateRequests = TravelEstimateRequestGate()
    @ObservationIgnored private var drivingEstimateRequests = TravelEstimateRequestGate()
    @ObservationIgnored private var lastDrivingAttempt: (originId: Station.ID, revision: Int?, date: Date)?
    private let now: () -> Date
    private let calculate: (MKDirections.Request) async throws -> RouteEstimate?
    private let cache: Cache

    init(now: @escaping () -> Date = Date.init, cache: Cache = Cache(),
         calculate: @escaping (MKDirections.Request) async throws -> RouteEstimate? = {
             let response = try await MKDirections(request: $0).calculate()
             return response.routes.first.map { RouteEstimate(expectedTravelTime: $0.expectedTravelTime, distance: $0.distance) }
         }) {
        self.now = now
        self.cache = cache
        self.calculate = calculate
    }

    @MainActor
    func refreshWalkingTimeEstimate(origin: Station, force: Bool, context: () -> Context) async {
        let initial = context()
        guard initial.isActive, initial.isViewingToday, initial.originId == origin.id,
              LocationInteractionPolicy.isAuthorized(initial.authorization),
              !Task.isCancelled, !walkingEstimateInFlight else { return }
        walkingEstimateInFlight = true
        defer { walkingEstimateInFlight = false }
        let requestID = walkingEstimateRequests.begin()
        let requestStartedAt = now()
        let requestRevision = initial.routeRevision
        guard let currentLocation = initial.location else {
            walkingTimeEstimate = nil
            return
        }

        let distanceToStation = currentLocation.distance(from: origin.location)
        guard SharedReachabilityModeStore.shouldRequestWalkingEstimate(distance: distanceToStation, originId: origin.id) else {
            walkingTimeEstimate = nil
            await cache.clear(mode: .walking)
            return
        }

        if !force, let walkingTimeEstimate, walkingTimeEstimate.isValid(for: origin, currentLocation: currentLocation, now: now()) {
            return
        }

        if !force, let cached = cache.estimate(mode: .walking, origin: origin, currentLocation: currentLocation, now: now()),
           cached.routeDistanceMeters != nil {
            walkingTimeEstimate = TravelTimeEstimate(originId: origin.id,
                sourceLocation: CLLocation(latitude: cached.sourceLatitude, longitude: cached.sourceLongitude),
                minutes: cached.minutes, fetchedAt: cached.fetchedAt, routeDistanceMeters: cached.routeDistanceMeters)
            return
        }

        let claim = force ? nil : await SharedRefreshClaim.acquire(.walking, revision: requestRevision, directory: cache.directory)
        defer { claim?.release() }
        let claimed = context()
        guard !Task.isCancelled, claimed.isActive, claimed.isViewingToday, claimed.originId == origin.id,
              claimed.routeRevision == requestRevision, LocationInteractionPolicy.isAuthorized(claimed.authorization) else { return }
        if !force, claim == nil {
            if let cached = cache.estimate(mode: .walking, origin: origin, currentLocation: currentLocation, now: now()) {
                walkingTimeEstimate = TravelTimeEstimate(originId: origin.id,
                    sourceLocation: CLLocation(latitude: cached.sourceLatitude, longitude: cached.sourceLongitude),
                    minutes: cached.minutes, fetchedAt: cached.fetchedAt, routeDistanceMeters: cached.routeDistanceMeters)
            }
            return
        }

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: currentLocation.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: origin.coordinate))
        request.transportType = .walking
        request.requestsAlternateRoutes = false

        do {
            let response = try await calculate(request)
            let latest = context()
            guard walkingEstimateRequests.accepts(requestID), latest.routeRevision == requestRevision,
                  let latestLocation = latest.location,
                  latestLocation.distance(from: currentLocation) < 50 else { return }
            guard latest.isViewingToday, latest.originId == origin.id, !Task.isCancelled else { return }
            guard LocationInteractionPolicy.isAuthorized(latest.authorization) else { return }
            guard let route = response,
                  let routeMinutes = SharedCacheValidation.travelMinutes(seconds: route.expectedTravelTime) else { return }

            let estimate = TravelTimeEstimate(
                originId: origin.id,
                sourceLocation: currentLocation,
                minutes: routeMinutes,
                fetchedAt: requestStartedAt,
                routeDistanceMeters: route.distance
            )
            guard estimate.isValid(for: origin, currentLocation: latestLocation, now: now()) else { return }
            walkingTimeEstimate = estimate
            await cache.save(
                mode: .walking,
                origin: origin,
                currentLocation: currentLocation,
                minutes: estimate.minutes,
                fetchedAt: estimate.fetchedAt,
                routeDistanceMeters: estimate.routeDistanceMeters,
                requestStartedAt: requestStartedAt
            )
        } catch {
            let latest = context()
            guard walkingEstimateRequests.accepts(requestID), latest.routeRevision == requestRevision else { return }
            guard latest.isViewingToday, latest.originId == origin.id, !Task.isCancelled else { return }
            // Keep useful guidance without renewing its original age or movement limits.
            ArrivalDiagnostics.record("Walking estimate refresh failed",
                detail: "\(error.localizedDescription); retained prior estimate within its existing freshness limits")
        }
    }

    @MainActor
    func refreshDriveTimeEstimate(origin: Station, force: Bool, context: () -> Context) async {
        let initial = context()
        guard initial.isActive, initial.isViewingToday, initial.originId == origin.id,
              LocationInteractionPolicy.isAuthorized(initial.authorization),
              !Task.isCancelled, !drivingEstimateInFlight else { return }
        let requestStartedAt = now()
        let requestRevision = initial.routeRevision
        guard let currentLocation = initial.location else {
            driveTimeEstimate = nil
            return
        }

        let distanceToStation = currentLocation.distance(from: origin.location)
        guard distanceToStation > StationTravelMode.atStationMeters else {
            driveTimeEstimate = nil
            lastDrivingAttempt = nil
            await cache.clear(mode: .driving)
            return
        }

        if let cached = cache.estimate(mode: .driving, origin: origin, currentLocation: currentLocation, now: now()),
           driveTimeEstimate?.isValid(for: origin, currentLocation: currentLocation, mode: .driving, now: now()) != true
                || cached.fetchedAt > (driveTimeEstimate?.fetchedAt ?? .distantPast) {
            driveTimeEstimate = TravelTimeEstimate(originId: origin.id,
                sourceLocation: CLLocation(latitude: cached.sourceLatitude, longitude: cached.sourceLongitude),
                minutes: cached.minutes, fetchedAt: cached.fetchedAt, routeDistanceMeters: cached.routeDistanceMeters)
        }
        if DiagnosticCollection.arrivals.enabled, let estimate = driveTimeEstimate?.sharedEstimate,
           estimate.originId == origin.id {
            if requestStartedAt >= estimate.expirationDate(mode: .driving, currentLocation: currentLocation) {
                ArrivalDiagnostics.record("Driving estimate expired", detail: "Past the age limit for this position")
            } else if !estimate.isValid(for: origin, currentLocation: currentLocation, mode: .driving, now: requestStartedAt) {
                ArrivalDiagnostics.record("Driving estimate invalidated", detail: "Route no longer valid at current location")
            } else if currentLocation.timestamp > estimate.fetchedAt && currentLocation.speed > 0.5 {
                ArrivalDiagnostics.record("Driving estimate retained", detail: "Newer moving fix; display only, not recommendation evidence")
            }
        }
        if !force, let driveTimeEstimate,
           driveTimeEstimate.isValid(for: origin, currentLocation: currentLocation, mode: .driving, now: now()),
           !driveTimeEstimate.sharedEstimate.needsDrivingRefresh(currentLocation: currentLocation, now: now()) { return }
        if !force, let attempt = lastDrivingAttempt,
           attempt.originId == origin.id, attempt.revision == requestRevision,
           (0..<30).contains(requestStartedAt.timeIntervalSince(attempt.date)) { return }

        drivingEstimateInFlight = true
        defer { drivingEstimateInFlight = false }
        let requestID = drivingEstimateRequests.begin()
        lastDrivingAttempt = (origin.id, requestRevision, requestStartedAt)
        ArrivalDiagnostics.record("Driving estimate refresh in progress", detail: "\(origin.name); \(force ? "manual refresh" : "automatic refresh")")

        let claim = force ? nil : await SharedRefreshClaim.acquire(.driving, revision: requestRevision, directory: cache.directory)
        defer { claim?.release() }
        let claimed = context()
        guard !Task.isCancelled, claimed.isActive, claimed.isViewingToday, claimed.originId == origin.id,
              claimed.routeRevision == requestRevision, LocationInteractionPolicy.isAuthorized(claimed.authorization) else { return }
        if !force, claim == nil {
            if let cached = cache.estimate(mode: .driving, origin: origin, currentLocation: currentLocation, now: now()) {
                driveTimeEstimate = TravelTimeEstimate(originId: origin.id,
                    sourceLocation: CLLocation(latitude: cached.sourceLatitude, longitude: cached.sourceLongitude),
                    minutes: cached.minutes, fetchedAt: cached.fetchedAt, routeDistanceMeters: cached.routeDistanceMeters)
            }
            return
        }

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: currentLocation.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: origin.coordinate))
        request.transportType = .automobile
        request.requestsAlternateRoutes = false

        do {
            let response = try await calculate(request)
            let latest = context()
            guard drivingEstimateRequests.accepts(requestID), latest.routeRevision == requestRevision,
                  let latestLocation = latest.location else { return }
            guard latest.isViewingToday, latest.originId == origin.id, !Task.isCancelled else { return }
            guard LocationInteractionPolicy.isAuthorized(latest.authorization) else { return }
            guard let route = response,
                  let routeMinutes = SharedCacheValidation.travelMinutes(seconds: route.expectedTravelTime) else {
                ArrivalDiagnostics.record("Driving estimate refresh failed", detail: "Maps returned no usable driving duration")
                return
            }
            let estimate = TravelTimeEstimate(
                originId: origin.id,
                sourceLocation: currentLocation,
                minutes: routeMinutes,
                fetchedAt: requestStartedAt
            )
            guard estimate.isValid(for: origin, currentLocation: latestLocation, mode: .driving, now: now()) else {
                ArrivalDiagnostics.record("Driving estimate discarded", detail: "Response too old or too far from request location")
                return
            }
            driveTimeEstimate = estimate
            await cache.save(
                mode: .driving,
                origin: origin,
                currentLocation: currentLocation,
                minutes: estimate.minutes,
                fetchedAt: estimate.fetchedAt,
                requestStartedAt: requestStartedAt
            )
        } catch {
            let latest = context()
            guard drivingEstimateRequests.accepts(requestID), latest.routeRevision == requestRevision else { return }
            guard latest.isViewingToday, latest.originId == origin.id, !Task.isCancelled else { return }
            // Failure does not invalidate a prior route; its original age and movement limits still apply.
            ArrivalDiagnostics.record("Driving estimate refresh failed",
                detail: "\(error.localizedDescription); retained prior estimate within its existing freshness limits")
        }
    }

}
