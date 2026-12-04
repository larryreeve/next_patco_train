import CoreLocation
import Foundation
import XCTest
@testable import PATCOLogic

@MainActor
final class TripProgressStoreTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_900_000_000)

    func testOriginStartupDoesNotLoadSchedule() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "2", destinationId: "3",
            manual: true, now: date, directory: root))
        let result = SharedRouteCoordinator.beginJourney(journey(), expectedRevision: route.revision,
            now: date, directory: root, loadStationIds: { XCTFail("Origin startup must not decode the schedule"); return [] })
        XCTAssertEqual(result?.journey?.key, "trip")
    }

    func testStartupReusesSynchronizedRouteRevision() async throws {
        var (routes, defaults) = try fixture()
        let read = routes.current
        var reads = 0
        routes.current = { reads += 1; return await read() }
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { self.date })
        await store.synchronize()
        let before = reads
        await store.begin(journey())
        XCTAssertEqual(store.session?.key, "trip")
        XCTAssertEqual(reads, before, "Startup must reuse the synchronized route revision")
    }

    func testIntermediateBoardingPreservesRouteAndSupportsArrivalInBothDirections() async throws {
        for (origin, destination) in [("2", "14"), ("14", "2")] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let original = try XCTUnwrap(SharedRouteCoordinator.commit(originId: origin,
                destinationId: destination, manual: true, now: date, directory: directory))
            let session = JourneyProgressSession(key: "intermediate",
                deepLink: "patconext://departure?origin=5&destination=\(destination)&departure=\(date.timeIntervalSince1970)",
                originName: "Westmont", destinationName: destination, departure: date,
                arrival: date.addingTimeInterval(600), stops: [])
            let started = try XCTUnwrap(SharedRouteCoordinator.beginJourney(session,
                expectedRevision: original.revision, now: date, directory: directory,
                explicitRestart: true, stationIds: ["1", "2", "3", "5", "14"]))
            XCTAssertEqual(started.journey?.key, session.key)
            XCTAssertEqual(started.originId, origin)
            XCTAssertEqual(started.savedOriginId, origin)
            XCTAssertEqual(started.revision, original.revision)
            let arrived = SharedRouteCoordinator.confirmTripArrival(originId: "5", destinationId: destination,
                expectedRevision: started.revision, now: date, directory: directory)
            XCTAssertEqual(arrived?.journey?.state, .arrived)
        }
    }

    func testBoardingOutsideRouteAndStaleRevisionAreRejected() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "3", destinationId: "14",
            manual: true, now: date, directory: directory))
        for (boarding, revision) in [("2", route.revision), ("14", route.revision),
                                     ("unknown", route.revision), ("5", route.revision - 1)] {
            let session = JourneyProgressSession(key: boarding,
                deepLink: "patconext://departure?origin=\(boarding)&destination=14&departure=\(date.timeIntervalSince1970)",
                originName: boarding, destinationName: "Locust", departure: date,
                arrival: date.addingTimeInterval(600), stops: [])
            let result = SharedRouteCoordinator.beginJourney(session, expectedRevision: revision,
                now: date, directory: directory, explicitRestart: true, stationIds: ["2", "3", "5", "14"])
            XCTAssertNil(result?.journey)
        }
    }

    private func fixture() throws -> (JourneyRouteStore, UserDefaults) {
        let name = "patco-progress-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        _ = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "2", destinationId: "3",
            manual: true, now: date, directory: directory))
        return (.live(directory: directory), defaults)
    }

    private func journey(key: String = "trip", destinationId: String = "3") -> JourneyProgressSession {
        JourneyProgressSession(key: key,
            deepLink: "patconext://departure?origin=2&destination=\(destinationId)&departure=\(date.timeIntervalSince1970)",
            originName: "Ashland", destinationName: "Woodcrest", departure: date,
            arrival: date.addingTimeInterval(600),
            stops: [.init(name: "Woodcrest", arrival: date.addingTimeInterval(600))])
    }

    func testIndependentStoresDoNotShareRouteOrCancellation() async throws {
        let (firstRoutes, firstDefaults) = try fixture()
        let (secondRoutes, secondDefaults) = try fixture()
        let first = TripProgressStore(defaults: firstDefaults, routes: firstRoutes, now: { self.date })
        let second = TripProgressStore(defaults: secondDefaults, routes: secondRoutes, now: { self.date })
        await first.begin(journey(key: "first"))
        await second.begin(journey(key: "second"))
        _ = await firstRoutes.cancel("first")
        await first.synchronize()
        await second.synchronize()
        XCTAssertEqual(first.session?.state, .cancelled)
        XCTAssertEqual(second.session?.state, .tracking)
        let persisted = await firstRoutes.current()?.journey?.key; XCTAssertEqual(persisted, "first")
        let secondPersisted = await secondRoutes.current()?.journey?.key; XCTAssertEqual(secondPersisted, "second")
    }

    func testExpirationUsesInjectedClockAndSurvivesRelaunch() async throws {
        let (routes, defaults) = try fixture()
        var now = date
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { now })
        await store.begin(journey())
        now = ScheduledTripExpiration.deadline(arrivalDate: journey().arrival).addingTimeInterval(-1)
        await store.synchronize()
        XCTAssertEqual(store.session?.state, .tracking)
        now = now.addingTimeInterval(1)
        await store.synchronize()
        XCTAssertEqual(store.session?.state, .expired)
        let restored = TripProgressStore(defaults: defaults, routes: routes, now: { now })
        await restored.synchronize()
        XCTAssertEqual(restored.session?.state, .expired)
    }

    func testRejectedStartPreservesCurrentJourneyAndPreferences() async throws {
        let (routes, defaults) = try fixture()
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { self.date })
        await store.begin(journey())
        await store.begin(journey(key: "wrong-route", destinationId: "14"), explicitRestart: true)
        XCTAssertEqual(store.session?.key, "trip")
        XCTAssertEqual(defaults.string(forKey: "tripProgressKey"), "trip")
        let persisted = await routes.current()?.journey?.key; XCTAssertEqual(persisted, "trip")
    }

    func testLegacySessionMigratesIntoOnlySuppliedRouteStore() async throws {
        let (routes, defaults) = try fixture()
        defaults.set(try JSONEncoder().encode(journey()), forKey: "journeyProgressSession")
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { self.date })
        await store.synchronize()
        XCTAssertEqual(store.session?.key, "trip")
        let persisted = await routes.current()?.journey?.key; XCTAssertEqual(persisted, "trip")
    }

    func testDisplayRecoveryCannotResurrectCancelledJourney() async throws {
        let (routes, defaults) = try fixture()
        let displayed = journey()
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { self.date })
        await store.begin(displayed)
        _ = await routes.cancel(displayed.key)
        await store.record(CLLocation(latitude: 0, longitude: 0), stations: [])
        XCTAssertEqual(store.session?.state, .cancelled)
        let persisted = await routes.current()?.journey?.state; XCTAssertEqual(persisted, .cancelled)
    }

    func testLocationReadingWithoutExplicitTrackingDoesNotCreateJourney() async throws {
        let (routes, defaults) = try fixture()
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { self.date })
        await store.record(CLLocation(latitude: 0, longitude: 0), stations: [])
        XCTAssertNil(store.session)
        let persisted = await routes.current()?.journey
        XCTAssertNil(persisted)
    }

    func testExplicitRestartRequiresNewKeyAndPreservesTripIdentity() async throws {
        let (routes, defaults) = try fixture()
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { self.date })
        await store.begin(journey())
        _ = await routes.cancel("trip")
        await store.begin(journey(key: "replacement"))
        XCTAssertEqual(store.session?.state, .cancelled)
        await store.begin(journey(key: "replacement"), explicitRestart: true)
        XCTAssertEqual(store.session?.key, "replacement")
        XCTAssertEqual(store.session?.state, .tracking)
    }

    func testCompletionCannotBeInferredFromStationName() async throws {
        let (routes, defaults) = try fixture()
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { self.date })
        await store.begin(journey())
        await store.complete(arrivingAt: "Woodcrest")
        XCTAssertEqual(store.session?.state, .tracking)
        let persisted = await routes.current()?.originId; XCTAssertEqual(persisted, "2")
    }

    func testRecordingPersistsToInjectedStoreAndRejectsStaleReadings() async throws {
        let (routes, defaults) = try fixture()
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let stations = PATCOScheduleStore(feed: feed).stations
        let origin = try XCTUnwrap(stations.first { $0.name == "Ashland" })
        let now = date.addingTimeInterval(60)
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { now })
        await store.begin(journey())
        func reading(at timestamp: Date) -> CLLocation {
            CLLocation(coordinate: origin.coordinate, altitude: 0, horizontalAccuracy: 5,
                       verticalAccuracy: 1, course: -1, speed: 0, timestamp: timestamp)
        }
        await store.record(reading(at: now.addingTimeInterval(-30)), stations: stations)
        XCTAssertTrue(store.progress.detectedStationIds.isEmpty)
        await store.record(reading(at: now), stations: stations)
        XCTAssertTrue(store.progress.detectedStationIds.contains(origin.id))
        let persisted = await routes.current()?.journeyProgress; XCTAssertEqual(persisted, store.progress)
        let restored = TripProgressStore(defaults: defaults, routes: routes, now: { now })
        await restored.synchronize()
        XCTAssertEqual(restored.progress, store.progress)
        XCTAssertEqual(restored.session, store.session)
        let progressBeforeStop = restored.progress
        _ = await routes.cancel("trip")
        await restored.synchronize()
        XCTAssertEqual(restored.session?.state, .cancelled)
        XCTAssertEqual(restored.progress, progressBeforeStop)
        await restored.begin(journey(key: "resumed"), explicitRestart: true)
        XCTAssertEqual(restored.session?.state, .tracking)
        XCTAssertEqual(restored.progress, progressBeforeStop, "Restarting the same trip must retain station progress")
        let resumed = await routes.current()
        XCTAssertEqual(resumed?.journeyProgress, progressBeforeStop)
        XCTAssertEqual(resumed?.journey?.key, "resumed")
    }

    func testFailedProgressWriteDoesNotPublishOrCacheUncommittedEvidence() async throws {
        var (routes, defaults) = try fixture()
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            TestPaths.repository.appendingPathComponent("NextPATCOTrain/Resources/patco_schedule.json")))
        let stations = PATCOScheduleStore(feed: feed).stations
        let origin = try XCTUnwrap(stations.first { $0.name == "Ashland" })
        routes.save = { _, _, _ in nil }
        let now = date.addingTimeInterval(60)
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { now })
        await store.begin(journey())
        let previous = store.progress
        let previousBytes = defaults.data(forKey: "tripProgress")
        await store.record(CLLocation(coordinate: origin.coordinate, altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: 0, timestamp: now), stations: stations)
        XCTAssertEqual(store.progress, previous)
        XCTAssertEqual(defaults.data(forKey: "tripProgress"), previousBytes)
    }

    func testOfflineRelaunchThenWidgetCancellationRejectsDelayedProgress() async throws {
        let (routes, defaults) = try fixture()
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let stations = PATCOScheduleStore(feed: feed).stations
        let origin = try XCTUnwrap(stations.first { $0.name == "Ashland" })
        var now = date.addingTimeInterval(30)
        let app = TripProgressStore(defaults: defaults, routes: routes, now: { now })
        await app.begin(journey())
        let fix = CLLocation(coordinate: origin.coordinate, altitude: 0, horizontalAccuracy: 5,
                             verticalAccuracy: 1, course: -1, speed: 0, timestamp: now)
        await app.record(fix, stations: stations)
        let accepted = app.progress
        XCTAssertTrue(accepted.detectedStationIds.contains(origin.id))
        now = now.addingTimeInterval(60)
        // No network or fresh location is available during reconstruction.
        let relaunched = TripProgressStore(defaults: defaults, routes: routes, now: { now })
        await relaunched.record(fix, stations: stations)
        XCTAssertEqual(relaunched.progress.detectedStationIds, accepted.detectedStationIds)
        XCTAssertEqual(relaunched.session?.key, "trip")
        _ = await routes.cancel("trip")
        await app.record(fix, stations: stations)
        _ = await routes.save(accepted, "trip", now)
        await relaunched.synchronize()
        XCTAssertEqual(app.session?.state, .cancelled)
        XCTAssertEqual(relaunched.session?.state, .cancelled)
        let persisted = await routes.current()?.destinationId; XCTAssertEqual(persisted, "3")
    }
}
