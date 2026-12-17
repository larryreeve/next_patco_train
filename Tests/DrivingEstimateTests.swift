#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import XCTest
import CoreLocation
import MapKit

final class DrivingEstimateTests: XCTestCase {
    @MainActor
    func testConcurrentAutomaticRequestsShareOneResult() async {
        let f = Fixture()
        defer { f.clean() }
        var requests = 0
        func controller() -> TravelEstimateController {
            TravelEstimateController(now: { f.now }, cache: f.cache, calculate: { _ in
                requests += 1
                try await Task.sleep(nanoseconds: 100_000_000)
                return .init(expectedTravelTime: 600, distance: 22_000)
            })
        }
        let first = controller(), second = controller()
        let task = Task { @MainActor in
            await first.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        }
        await second.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        await task.value
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(first.driveTimeEstimate?.minutes, 10)
        XCTAssertEqual(second.driveTimeEstimate?.minutes, 10)
        XCTAssertEqual(first.driveTimeEstimate?.fetchedAt, second.driveTimeEstimate?.fetchedAt)
    }

    @MainActor
    func testWalkingFailureRetainsOriginalFreshnessAndEventuallyExpires() async {
        let f = Fixture()
        defer { f.clean() }
        f.meters = 0.2 * 111_195 - 500
        var fail = false
        let controller = TravelEstimateController(now: { f.now }, cache: f.cache, calculate: { _ in
            if fail { throw URLError(.notConnectedToInternet) }
            return .init(expectedTravelTime: 600, distance: 500)
        })
        await controller.refreshWalkingTimeEstimate(origin: f.origin, force: true, context: { f.context })
        let initial = controller.walkingTimeEstimate
        XCTAssertNotNil(initial)
        fail = true
        f.now.addTimeInterval(10)
        await controller.refreshWalkingTimeEstimate(origin: f.origin, force: true, context: { f.context })
        XCTAssertEqual(controller.walkingTimeEstimate?.fetchedAt, initial?.fetchedAt)
        XCTAssertEqual(controller.walkingTimeEstimate?.minutes, initial?.minutes)
        f.now.addTimeInterval(3600)
        XCTAssertFalse(controller.walkingTimeEstimate?.isValid(for: f.origin, currentLocation: f.location, now: f.now) ?? true)
    }

    @MainActor
    func testStationExitAutomaticallyRequestsDrivingAgain() async {
        let f = Fixture()
        defer { f.clean() }
        var requests = 0
        let controller = TravelEstimateController(now: { f.now }, cache: f.cache, calculate: { _ in
            requests += 1
            return .init(expectedTravelTime: 600, distance: 22_000)
        })
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        XCTAssertEqual(requests, 1)
        f.now.addTimeInterval(1)
        f.meters = 0.2 * 111_195
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        XCTAssertNil(controller.driveTimeEstimate)
        XCTAssertEqual(requests, 1, "Being at the station must not request driving directions")
        f.now.addTimeInterval(1)
        f.meters -= 500
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        XCTAssertEqual(requests, 2, "Station exit must not need a manual refresh or wait for the prior retry window")
        XCTAssertNotNil(controller.driveTimeEstimate)
    }

    func testAutomaticRefreshResolvesStationExitBeforeChoosingMode() throws {
        let source = try String(contentsOfFile: "NextPATCOTrain/HomeScreenModel.swift", encoding: .utf8)
        let body = try XCTUnwrap(source.components(separatedBy: "private func refreshTravelTimeEstimatesNow").last)
        let preparation = try XCTUnwrap(body.range(of: "adoptSharedTrip(prepared.snapshot)"))
        let mode = try XCTUnwrap(body.range(of: "let mode = prepared.snapshot.guidance?.mode"))
        XCTAssertLessThan(preparation.lowerBound, mode.lowerBound)
        XCTAssertTrue(source.contains("await travelEstimateActions.run"))
    }

    @MainActor
    func testAppearanceAndActivationShareRefreshEvenAfterCompletion() async {
        let coordinator = AppRefreshCoordinator()
        XCTAssertTrue(coordinator.beginForegroundRefresh())
        await coordinator.refresh(requestLocation: {}, specialSchedules: {}, scheduleFeed: {}, alerts: {}, travelEstimates: {})
        XCTAssertFalse(coordinator.isRefreshing)
        XCTAssertFalse(coordinator.beginForegroundRefresh(), "A later activation callback must not restart the hourglass")
        var manualRefreshes = 0
        await coordinator.refresh(requestLocation: { manualRefreshes += 1 }, specialSchedules: {}, scheduleFeed: {}, alerts: {}, travelEstimates: {})
        XCTAssertEqual(manualRefreshes, 1, "Manual refresh remains available")
        coordinator.enteredBackground()
        XCTAssertTrue(coordinator.beginForegroundRefresh(), "Returning from background must refresh again")
        XCTAssertFalse(coordinator.beginForegroundRefresh())
    }

    @MainActor
    func testSequentialAutomaticRefreshReusesEstimateButManualRefreshRecalculates() async {
        let f = Fixture()
        defer { f.clean() }
        var requests = 0
        let controller = TravelEstimateController(now: { f.now }, cache: f.cache, calculate: { _ in
            requests += 1
            return .init(expectedTravelTime: 600, distance: 22_000)
        })
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        f.now.addTimeInterval(1)
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        XCTAssertEqual(requests, 1)
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: true, context: { f.context })
        XCTAssertEqual(requests, 2)
    }

    func testHomeAutomaticRefreshDoesNotForceTravelEstimates() throws {
        let source = try String(contentsOfFile: "NextPATCOTrain/HomeScreenModel.swift", encoding: .utf8)
        XCTAssertTrue(source.contains("refreshTravelTimeEstimatesNow(origin: origin, force: forceLocationRefresh)"))
        XCTAssertTrue(source.contains("refreshWalkingTimeEstimate(origin: origin, force: force)"))
        XCTAssertTrue(source.contains("refreshDriveTimeEstimate(origin: origin, force: force)"))
        XCTAssertFalse(source.contains("async let driving:"))
        XCTAssertFalse(source.contains("refreshDriveTimeEstimate(origin: origin, force: true)"))
    }

    @MainActor
    private final class Fixture {
        var now = Date(timeIntervalSince1970: 1_790_000_000)
        let origin = Station(id: "drive-test", code: "DT", name: "Station", latitude: 40.2,
                             longitude: -75, zone: "1", url: "")
        let suite = "DrivingEstimateTests.\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        lazy var defaults = UserDefaults(suiteName: suite)!
        lazy var cache = TravelEstimateController.Cache(defaults: defaults, directory: directory)
        var meters: Double = 0
        var revision: Int? = 1
        var authorized = true
        var active = true
        var location: CLLocation {
            CLLocation(coordinate: .init(latitude: 40 + meters / 111_195, longitude: -75), altitude: 0,
                       horizontalAccuracy: 5, verticalAccuracy: 1, timestamp: now)
        }
        var context: TravelEstimateController.Context {
            .init(isActive: active, isViewingToday: true, originId: origin.id, routeRevision: revision,
                  location: location, authorization: authorized ? .authorizedAlways : .denied)
        }
        func clean() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @MainActor
    func testMovingDriverAcceptsMapsResponseAndRefreshesWithoutGaps() async {
        let f = Fixture()
        defer { f.clean() }
        var requests = 0
        let controller = TravelEstimateController(now: { f.now }, cache: f.cache, calculate: { _ in
            requests += 1
            // Ten seconds of normal driving during a Maps request used to discard every response.
            f.now.addTimeInterval(10)
            f.meters += 200
            return .init(expectedTravelTime: 600, distance: 22_000)
        })
        let start = f.now
        for _ in 0..<6 {
            await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
            XCTAssertNotNil(controller.driveTimeEstimate)
            for _ in 0..<20 {
                f.now.addTimeInterval(1)
                f.meters += 20
                XCTAssertNotNil(f.cache.estimate(mode: .driving, origin: f.origin, currentLocation: f.location, now: f.now))
                await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
            }
        }
        XCTAssertGreaterThanOrEqual(requests, 6)
        XCTAssertLessThanOrEqual(Double(requests), f.now.timeIntervalSince(start) / 30 + 1,
                                 "GPS callbacks must not cause a Maps request storm")
    }

    @MainActor
    func testFailureRetainsFreshEstimateAndRateLimitsRetry() async {
        let f = Fixture()
        defer { f.clean() }
        enum Failure: Error { case offline }
        var requests = 0
        let controller = TravelEstimateController(now: { f.now }, cache: f.cache, calculate: { _ in
            requests += 1
            if requests > 1 { throw Failure.offline }
            return .init(expectedTravelTime: 600, distance: 22_000)
        })
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        let fetchedAt = controller.driveTimeEstimate!.fetchedAt
        f.now.addTimeInterval(30)
        f.meters = 600
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(controller.driveTimeEstimate?.fetchedAt, fetchedAt)
        XCTAssertNotNil(f.cache.estimate(mode: .driving, origin: f.origin, currentLocation: f.location, now: f.now))
        for _ in 0..<10 {
            await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        }
        XCTAssertEqual(requests, 2)
        f.now.addTimeInterval(30)
        XCTAssertNil(f.cache.estimate(mode: .driving, origin: f.origin, currentLocation: f.location, now: f.now),
                     "A failed request must not extend the old estimate's moving lifetime")
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        XCTAssertEqual(requests, 3)
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: true, context: { f.context })
        XCTAssertEqual(requests, 4, "Manual refresh bypasses the automatic retry interval")
    }

    @MainActor
    func testStationaryEstimateRefreshesBeforeExpiry() async {
        let f = Fixture()
        defer { f.clean() }
        var requests = 0
        let controller = TravelEstimateController(now: { f.now }, cache: f.cache, calculate: { _ in
            requests += 1
            return .init(expectedTravelTime: 600, distance: 22_000)
        })
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        f.now.addTimeInterval(239)
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        XCTAssertEqual(requests, 1)
        f.now.addTimeInterval(1)
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        XCTAssertEqual(requests, 2)
    }

    @MainActor
    func testDrivingBoundsAndWalkingPolicyRemainStrict() {
        let f = Fixture()
        defer { f.clean() }
        let source = f.location
        let estimate = TravelTimeEstimate(originId: f.origin.id, sourceLocation: source, minutes: 10, fetchedAt: f.now)
        f.meters = 500
        f.now.addTimeInterval(59)
        XCTAssertTrue(estimate.isValid(for: f.origin, currentLocation: f.location, mode: .driving, now: f.now))
        XCTAssertFalse(estimate.isValid(for: f.origin, currentLocation: f.location, mode: .walking, now: f.now))
        f.now.addTimeInterval(1)
        XCTAssertFalse(estimate.isValid(for: f.origin, currentLocation: f.location, mode: .driving, now: f.now))
        f.now.addTimeInterval(-50)
        f.meters = 1_100
        XCTAssertFalse(estimate.isValid(for: f.origin, currentLocation: f.location, mode: .driving, now: f.now))
        f.now = estimate.fetchedAt.addingTimeInterval(-1)
        f.meters = 0
        XCTAssertFalse(estimate.isValid(for: f.origin, currentLocation: f.location, mode: .driving, now: f.now))
    }

    @MainActor
    func testOldOrObsoleteResponsesCannotPublish() async {
        let f = Fixture()
        defer { f.clean() }
        for change in 0..<4 {
            f.revision = 1
            f.authorized = true
            f.meters = 0
            let controller = TravelEstimateController(now: { f.now }, cache: f.cache, calculate: { _ in
                switch change {
                case 0: f.now.addTimeInterval(61); f.meters = 200
                case 1: f.meters = 1_100
                case 2: f.revision = 2
                default: f.authorized = false
                }
                return .init(expectedTravelTime: 600, distance: 22_000)
            })
            await controller.refreshDriveTimeEstimate(origin: f.origin, force: true, context: { f.context })
            XCTAssertNil(controller.driveTimeEstimate)
        }
    }

    @MainActor
    func testSharedGuidanceExpiresMovingEstimateWithoutNewLocation() throws {
        let f = Fixture()
        defer { f.clean() }
        let estimate = TravelTimeEstimate(originId: f.origin.id, sourceLocation: f.location, minutes: 10, fetchedAt: f.now)
        f.meters = 500
        f.now.addTimeInterval(30)
        let guidance = SharedTripState.Guidance(
            location: .init(latitude: f.location.coordinate.latitude, longitude: -75,
                            horizontalAccuracy: 5, timestamp: f.now), mode: .driving, travelMinutes: 10,
            estimateSource: "Maps estimate", estimateFetchedAt: estimate.fetchedAt,
            estimateExpiresAt: estimate.sharedEstimate.expirationDate(mode: .driving, currentLocation: f.location))
        XCTAssertTrue(guidance.hasFreshMapsEstimate(at: f.now))
        XCTAssertEqual(guidance.expirationDate, estimate.fetchedAt.addingTimeInterval(60))
        XCTAssertFalse(guidance.hasFreshMapsEstimate(at: f.now.addingTimeInterval(30)))
        let prior = SharedTripState.Guidance(location: guidance.location, mode: .driving, travelMinutes: 10,
            estimateSource: "Maps estimate", estimateFetchedAt: estimate.fetchedAt)
        XCTAssertTrue(SharedTripState.Guidance.meaningfullyChanged(from: prior, to: guidance, at: f.now),
                      "A shorter moving deadline must update widget timelines")
        let roundTrip = try JSONDecoder().decode(SharedTripState.Guidance.self, from: JSONEncoder().encode(guidance))
        XCTAssertEqual(roundTrip.expirationDate, guidance.expirationDate)
    }

    @MainActor
    func testConcurrentRefreshesShareOneMapsRequest() async {
        let f = Fixture()
        defer { f.clean() }
        var continuation: CheckedContinuation<TravelEstimateController.RouteEstimate?, Never>?
        var requests = 0
        let controller = TravelEstimateController(now: { f.now }, cache: f.cache, calculate: { _ in
            requests += 1
            return await withCheckedContinuation { continuation = $0 }
        })
        let refresh = Task { @MainActor in
            await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        }
        for _ in 0..<1_000 {
            if continuation != nil { break }
            await Task.yield()
        }
        XCTAssertTrue(controller.drivingEstimateInFlight)
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: false, context: { f.context })
        await controller.refreshDriveTimeEstimate(origin: f.origin, force: true, context: { f.context })
        XCTAssertEqual(requests, 1)
        continuation?.resume(returning: .init(expectedTravelTime: 600, distance: 22_000))
        await refresh.value
        XCTAssertFalse(controller.drivingEstimateInFlight)
        XCTAssertNotNil(controller.driveTimeEstimate)
    }
}
