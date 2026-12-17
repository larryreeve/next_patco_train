import ActivityKit
import CoreLocation
import MapKit
import SwiftUI
import WidgetKit
import AppIntents

@MainActor
private final class BoundedWidgetDirections {
    struct RouteEstimate: Sendable {
        let expectedTravelTime: TimeInterval
        let distance: Double
    }
    private let directions: MKDirections
    struct Failure: Error {
        let reason: String
        var transient = false
    }
    private typealias Response = Result<RouteEstimate, Failure>
    private var continuation: CheckedContinuation<Response, Never>?
    private var timeout: Task<Void, Never>?

    private init(_ request: MKDirections.Request) {
        directions = MKDirections(request: request)
    }

    static func calculate(_ request: MKDirections.Request, until deadline: Date) async -> Result<RouteEstimate, Failure> {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return .failure(Failure(reason: "Deadline before request")) }
        let operation = BoundedWidgetDirections(request)
        return await withCheckedContinuation { continuation in
            operation.continuation = continuation
            operation.timeout = Task {
                do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
                catch { return }
                SharedWidgetDiagnostics.record("Widget Maps deadline reached",
                    detail: "4-second limit; cancelling directions and retaining existing valid guidance or scheduled times")
                operation.directions.cancel()
                operation.finish(.failure(Failure(reason: "Maps deadline reached")))
            }
            // The widget needs time and distance, not route geometry or directions.
            operation.directions.calculateETA { response, error in
                let result: Response
                if let response {
                    result = .success(RouteEstimate(expectedTravelTime: response.expectedTravelTime, distance: response.distance))
                } else if let error = error as NSError? {
                    let transient = error.domain == NSURLErrorDomain &&
                        [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost].contains(error.code)
                    let category: String
                    if error.domain == NSURLErrorDomain {
                        category = error.code == NSURLErrorTimedOut ? "Network timeout" : "Network error"
                    } else if error.domain == MKErrorDomain && error.code == MKError.Code.directionsNotFound.rawValue {
                        category = "No route available"
                    } else {
                        category = "Maps error"
                    }
                    result = .failure(Failure(reason: "\(category) (\(error.domain) \(error.code))", transient: transient))
                } else {
                    result = .failure(Failure(reason: "No ETA returned"))
                }
                Task { @MainActor in operation.finish(result) }
            }
        }
    }

    private func finish(_ response: Response) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        continuation.resume(returning: response)
    }
}

enum WidgetTravelTimeEstimator {
    // Persist only the latest failure per mode across extension launches.
    private struct FailureStreak: Codable {
        let revision: Int
        let date: Date
        let count: Int
    }

    private static func streak(_ key: String, revision: Int?) -> FailureStreak? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode(FailureStreak.self, from: data),
              value.revision == revision else { return nil }
        return value
    }

    @MainActor private static var walkingRequests = TravelEstimateRequestGate()
    @MainActor private static var drivingRequests = TravelEstimateRequestGate()
    @MainActor private static var pendingEstimates: [String: Task<Bool, Never>] = [:]
    @MainActor
    static func refresh(
        mode: WidgetCatchStatus.TravelMode,
        origin: Station,
        currentLocation: CLLocation,
        force: Bool,
        automatic: Bool = false,
        deadline: Date? = nil,
        ticket: WidgetActionProgress.Ticket? = nil
    ) async -> Bool {
        let lastCompletion = WidgetRefreshState.actionCompletedAt
        let revision = await SharedStorageExecutor.run { SharedRouteCoordinator.current()?.revision }
        let key = "\(origin.id)|\(mode)|\(revision ?? -1)|\(currentLocation.coordinate.latitude)|\(currentLocation.coordinate.longitude)|\(force)|\(ticket?.id.uuidString ?? "provider")"
        if let pending = pendingEstimates[key] { return await pending.value }
        if automatic, ticket == nil, WidgetRefreshState.guidanceAllowed,
           WidgetActionProgress.current() == nil,
           currentLocation.distance(from: origin.location) > 150,
           let estimate = SharedTravelTimeEstimateCache.estimate(
                mode: mode == .walking ? .walking : .driving, origin: origin, currentLocation: currentLocation),
           let revision {
            let now = Date()
            var reusable = estimate.matchesRecentWidgetRequest(at: now, location: currentLocation)
            if !reusable, now.timeIntervalSince(estimate.fetchedAt) < 240,
               (0...25).contains(currentLocation.horizontalAccuracy), currentLocation.speed <= 0.5,
               let trip = await SharedTripState.currentAsync(), trip.routeRevision == revision,
               trip.origin.id == origin.id, let guidance = trip.guidance,
               guidance.mode == (mode == .walking ? .walking : .driving),
               guidance.estimateFetchedAt == estimate.fetchedAt, !guidance.movementDetected,
               guidance.stationaryConfirmed == true || guidance.positionConfirmed == true,
               currentLocation.timestamp >= guidance.location.timestamp,
               currentLocation.distance(from: guidance.location.location) < 25 {
                if var updated = SharedTripState.Guidance.resolve(origin: origin,
                    departureDate: trip.departures.first?.departureDate ?? now, location: currentLocation, now: now),
                   updated.mode == guidance.mode, updated.estimateFetchedAt == estimate.fetchedAt {
                    updated.corroborateStationaryPosition(with: guidance)
                    reusable = !updated.movementDetected && updated.hasFreshMapsEstimate(at: now)
                        && (updated.stationaryConfirmed == true || updated.positionConfirmed == true)
                }
            }
            if reusable {
                SharedWidgetDiagnostics.record("Widget travel estimate reused",
                    detail: "Automatic refresh; valid Maps estimate age \(Int(now.timeIntervalSince(estimate.fetchedAt))) sec")
                return true
            }
        }
        let task = Task { @MainActor in
            let coordinate = automatic && ticket == nil
            let claim = coordinate ? await SharedRefreshClaim.acquire(mode == .walking ? .walking : .driving, revision: revision) : nil
            defer { claim?.release() }
            if coordinate {
                guard WidgetRefreshState.guidanceAllowed, WidgetActionProgress.current() == nil,
                      WidgetRefreshState.actionCompletedAt == lastCompletion else { return false }
                // The app may have saved an ETA and released its claim between
                // our first cache lookup and acquisition on the storage queue.
                if currentLocation.distance(from: origin.location) > 150,
                   SharedTravelTimeEstimateCache.estimate(mode: mode == .walking ? .walking : .driving,
                    origin: origin, currentLocation: currentLocation)?.matchesRecentWidgetRequest(at: Date(), location: currentLocation) == true {
                    return true
                }
                if claim == nil { return false }
                if let failure = streak("widget.maps.failure.\(mode)", revision: revision),
                   (0..<30).contains(Date().timeIntervalSince(failure.date)) {
                    WidgetRefreshHealth.current?.recordMapsFailure(mode: "\(mode)", count: failure.count, skipped: true)
                    return false
                }
            }
            return await performRefresh(mode: mode, origin: origin, currentLocation: currentLocation, force: force,
                                 requestRevision: revision, ticket: ticket, lastCompletion: lastCompletion, deadline: deadline)
        }
        pendingEstimates[key] = task
        defer { pendingEstimates[key] = nil }
        return await task.value
    }

    @MainActor
    private static func performRefresh(mode: WidgetCatchStatus.TravelMode, origin: Station,
                                       currentLocation: CLLocation, force: Bool, requestRevision: Int?,
                                       ticket: WidgetActionProgress.Ticket?, lastCompletion: Date?, deadline: Date?) async -> Bool {
        guard WidgetRefreshState.guidanceAllowed,
              WidgetRefreshState.actionCompletedAt == lastCompletion,
              WidgetActionProgress.current()?.id == ticket?.id else { return false }
        let requestStartedAt = Date()
        let distanceToStation = currentLocation.distance(from: origin.location)
        let cacheMode: SharedTravelTimeEstimateCache.Mode
        let transportType: MKDirectionsTransportType

        switch mode {
        case .walking:
            guard distanceToStation > 150 else {
                _ = await SharedStorageExecutor.run {
                    SharedTravelTimeEstimateCache.clear(mode: .walking, ifNotNewerThan: requestStartedAt)
                }
                return false
            }
            cacheMode = .walking
            transportType = .walking
        case .driving:
            guard distanceToStation > 150 else {
                _ = await SharedStorageExecutor.run {
                    SharedTravelTimeEstimateCache.clear(mode: .driving, ifNotNewerThan: requestStartedAt)
                }
                return false
            }
            cacheMode = .driving
            transportType = .automobile
        }

        // Reuse the route estimate, not its old location or catchability result.
        if !force, let estimate = SharedTravelTimeEstimateCache.estimate(
            mode: cacheMode, origin: origin, currentLocation: currentLocation, onMiss: { reason in
                WidgetRefreshHealth.current?.update {
                    $0.operations = ($0.operations ?? [:]).merging(["\(cacheMode.rawValue) cache": reason]) { _, new in new }
                }
            }
        ) {
            SharedWidgetDiagnostics.record("Widget travel estimate reused",
                detail: "\(cacheMode.rawValue); \(estimate.minutes) min; original estimate age \(Int(Date().timeIntervalSince(estimate.fetchedAt))) sec")
            return true
        }

        // A cache hit must not invalidate a manual Maps request still in flight.
        let requestID = mode == .walking ? walkingRequests.begin() : drivingRequests.begin()
        SharedWidgetDiagnostics.record("Widget Maps estimate requested",
            detail: "\(cacheMode.rawValue); \(force ? "forced refresh" : "cache absent or invalid")")
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: currentLocation.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: origin.coordinate))
        request.transportType = transportType
        request.requestsAlternateRoutes = false

        // Both attempts share the original Maps budget and the caller's earlier deadline.
        let end = min(deadline ?? .distantFuture, Date().addingTimeInterval(WidgetPreparationPolicy.mapsTimeout))
        var result = await BoundedWidgetDirections.calculate(request, until: end)
        if case .failure(let failure) = result, failure.transient,
           end.timeIntervalSinceNow >= 1, !Task.isCancelled, WidgetRefreshState.guidanceAllowed,
           WidgetRefreshState.actionCompletedAt == lastCompletion,
           WidgetActionProgress.current()?.id == ticket?.id,
           (mode == .walking ? walkingRequests.accepts(requestID) : drivingRequests.accepts(requestID)),
           SharedRouteCoordinator.current()?.revision == requestRevision {
            WidgetRefreshHealth.current?.update { $0.maps.append("\(failure.reason) (retrying)") }
            result = await BoundedWidgetDirections.calculate(request, until: end)
        }
        var outcome = "Invalid ETA"
        let failureKey = "widget.maps.failure.\(mode)"
        defer { WidgetRefreshHealth.current?.update { $0.maps.append(outcome) } }
        let travelTime: BoundedWidgetDirections.RouteEstimate
        switch result {
        case .success(let estimate):
            travelTime = estimate
        case .failure(let failure):
            if let requestRevision, SharedRouteCoordinator.current()?.revision == requestRevision,
               (mode == .walking ? walkingRequests.accepts(requestID) : drivingRequests.accepts(requestID)) {
                let count = (streak(failureKey, revision: requestRevision)?.count ?? 0) + 1
                let value = FailureStreak(revision: requestRevision, date: Date(), count: count)
                UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: failureKey)
                WidgetRefreshHealth.current?.recordMapsFailure(mode: "\(mode)", count: count)
            }
            var cacheStatus = "valid cache retained"
            _ = SharedTravelTimeEstimateCache.estimate(mode: cacheMode, origin: origin,
                currentLocation: currentLocation, onMiss: { cacheStatus = "cache: " + $0 })
            outcome = "\(cacheMode.rawValue): \(failure.reason); \(cacheStatus)"
            SharedWidgetDiagnostics.record("Widget Maps estimate unavailable", detail: outcome)
            return false
        }
        guard WidgetRefreshState.guidanceAllowed, !Task.isCancelled,
              (mode == .walking ? walkingRequests.accepts(requestID) : drivingRequests.accepts(requestID)),
              let route = await SharedStorageExecutor.run({ SharedRouteCoordinator.current() }),
              route.revision == requestRevision, route.originId == origin.id,
              let latestLocation = SharedCurrentLocationCache.location(),
              LocationGuidancePolicy.isUsable(latestLocation, maxAge: 180),
              latestLocation.distance(from: currentLocation) < (mode == .walking ? 50 : 100) else {
            outcome = "Discarded"
            SharedWidgetDiagnostics.record("Widget Maps estimate discarded",
                detail: "\(cacheMode.rawValue); request superseded, route/location changed, permission setting changed, or work cancelled")
            return false
        }

        guard let minutes = SharedCacheValidation.travelMinutes(seconds: travelTime.expectedTravelTime),
              travelTime.distance.isFinite, travelTime.distance >= 0 else { return false }
        UserDefaults.standard.removeObject(forKey: failureKey)
        let saved = await SharedStorageExecutor.run {
            guard WidgetActionProgress.current()?.id == ticket?.id,
                  WidgetRefreshState.actionCompletedAt == lastCompletion else { return false }
            return SharedTravelTimeEstimateCache.save(
                mode: cacheMode, origin: origin, currentLocation: currentLocation, minutes: minutes,
                routeDistanceMeters: travelTime.distance, requestStartedAt: requestStartedAt)
        }
        outcome = saved ? "Saved" : "Not saved"
        SharedWidgetDiagnostics.record(saved ? "Widget Maps estimate saved" : "Widget Maps estimate not saved",
            detail: "\(cacheMode.rawValue); \(minutes) min; route revision \(requestRevision.map(String.init) ?? "none")")
        return saved
    }
}
