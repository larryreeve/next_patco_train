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
        guard context().isActive, context().isViewingToday, context().originId == origin.id,
              !Task.isCancelled, !walkingEstimateInFlight else { return }
        walkingEstimateInFlight = true
        defer { walkingEstimateInFlight = false }
        let requestID = walkingEstimateRequests.begin()
        let requestStartedAt = now()
        let requestRevision = context().routeRevision
        guard let currentLocation = context().location else {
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

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: currentLocation.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: origin.coordinate))
        request.transportType = .walking
        request.requestsAlternateRoutes = false

        do {
            let response = try await calculate(request)
            guard walkingEstimateRequests.accepts(requestID), context().routeRevision == requestRevision,
                  let latestLocation = context().location,
                  latestLocation.distance(from: currentLocation) < 50 else { return }
            guard context().isViewingToday, context().originId == origin.id, !Task.isCancelled else { return }
            guard LocationInteractionPolicy.isAuthorized(context().authorization) else { return }
            guard let route = response,
                  let routeMinutes = SharedCacheValidation.travelMinutes(seconds: route.expectedTravelTime) else { return }

            let estimate = TravelTimeEstimate(
                originId: origin.id,
                sourceLocation: currentLocation,
                minutes: routeMinutes,
                fetchedAt: now(),
                routeDistanceMeters: route.distance
            )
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
            guard walkingEstimateRequests.accepts(requestID), context().routeRevision == requestRevision else { return }
            guard context().isViewingToday, context().originId == origin.id, !Task.isCancelled else { return }
            walkingTimeEstimate = nil
            await cache.clear(mode: .walking, ifNotNewerThan: requestStartedAt, originId: origin.id)
        }
    }

    @MainActor
    func refreshDriveTimeEstimate(origin: Station, force: Bool, context: () -> Context) async {
        guard context().isActive, context().isViewingToday, context().originId == origin.id,
              LocationInteractionPolicy.isAuthorized(context().authorization),
              !Task.isCancelled, !drivingEstimateInFlight else { return }
        let requestStartedAt = now()
        let requestRevision = context().routeRevision
        guard let currentLocation = context().location else {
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
        ArrivalDiagnostics.record("Driving estimate requested", detail: "\(origin.name); \(force ? "manual refresh" : "automatic refresh")")

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: currentLocation.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: origin.coordinate))
        request.transportType = .automobile
        request.requestsAlternateRoutes = false

        do {
            let response = try await calculate(request)
            guard drivingEstimateRequests.accepts(requestID), context().routeRevision == requestRevision,
                  let latestLocation = context().location else { return }
            guard context().isViewingToday, context().originId == origin.id, !Task.isCancelled else { return }
            guard LocationInteractionPolicy.isAuthorized(context().authorization) else { return }
            guard let route = response,
                  let routeMinutes = SharedCacheValidation.travelMinutes(seconds: route.expectedTravelTime) else { return }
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
            guard drivingEstimateRequests.accepts(requestID), context().routeRevision == requestRevision else { return }
            guard context().isViewingToday, context().originId == origin.id, !Task.isCancelled else { return }
            // Failure does not invalidate a prior route; its original age and movement limits still apply.
            ArrivalDiagnostics.record("Driving estimate refresh failed",
                detail: "\(error.localizedDescription); retained prior estimate within its existing freshness limits")
        }
    }

}
