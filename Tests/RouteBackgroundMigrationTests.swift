import Darwin
import Foundation
import XCTest
@testable import PATCOLogic

@MainActor
final class RouteBackgroundMigrationTests: XCTestCase {
    private func fixture() throws -> (URL, SharedRouteCoordinator.Route, JourneyProgressSession) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "2", destinationId: "3",
            manual: true, now: now, directory: root))
        let session = JourneyProgressSession(key: "background-trip",
            deepLink: "patconext://departure?origin=2&destination=3&departure=\(now.timeIntervalSince1970)",
            originName: "Ashland", destinationName: "Woodcrest", departure: now,
            arrival: now.addingTimeInterval(600), stops: [])
        return (root, route, session)
    }

    func testBlockedRouteStorageDoesNotBlockMainActorOrPublishUncommittedJourney() async throws {
        let (root, _, session) = try fixture()
        let started = expectation(description: "Storage worker occupied")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let blocker = Task {
            await SharedStorageExecutor.run {
                XCTAssertFalse(Thread.isMainThread)
                started.fulfill()
                return release.wait(timeout: .now() + 5) == .success
            }
        }
        await fulfillment(of: [started], timeout: 2)
        let suite = "patco-background-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TripProgressStore(defaults: defaults, routes: .live(directory: root))
        let begin = Task { await store.begin(session) }
        await Task.yield()
        XCTAssertTrue(Thread.isMainThread)
        XCTAssertNil(store.session)
        XCTAssertNil(defaults.string(forKey: "tripProgressKey"))
        release.signal()
        let mainReleasedWorker = await blocker.value
        XCTAssertTrue(mainReleasedWorker, "The main actor must release storage before its timeout")
        await begin.value
        XCTAssertEqual(store.session?.key, session.key)
    }

    func testSerialUIActionsRemainOrderedAcrossStorageSuspension() async {
        let actions = MainActorSerialActions()
        let started = expectation(description: "First action suspended")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        var events: [String] = []
        let first = actions.submit {
            events.append("first-start")
            let released = await SharedStorageExecutor.run {
                started.fulfill()
                return release.wait(timeout: .now() + 5) == .success
            }
            XCTAssertTrue(released)
            events.append("first-committed")
        }
        let second = actions.submit { events.append("second") }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(events, ["first-start"])
        release.signal()
        await first.value
        await second.value
        XCTAssertEqual(events, ["first-start", "first-committed", "second"])
    }

    func testContendedRouteWriteRejectsWithoutEffectsAndCanRetry() async throws {
        let (root, route, session) = try fixture()
        let routes = JourneyRouteStore.live(directory: root)
        _ = await routes.begin(session, route.revision, Date(), false)
        let descriptor = open(root.appendingPathComponent("route.lock").path, O_RDWR)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        defer { flock(descriptor, LOCK_UN) }
        var effects: [String] = []
        let actions = TrackingActions(current: routes.current, cancelJourney: routes.cancel,
            confirmArrival: routes.arrive, synchronize: { effects.append("sync") },
            stopLocation: { _ in effects.append("location") }, endActivity: { _ in effects.append("display") },
            changed: { effects.append("changed") })
        let blocked = await actions.cancel(key: session.key)
        XCTAssertFalse(blocked)
        XCTAssertTrue(effects.isEmpty)
        XCTAssertTrue(Thread.isMainThread)
        XCTAssertEqual(flock(descriptor, LOCK_UN), 0)
        let retried = await actions.cancel(key: session.key)
        XCTAssertTrue(retried)
        XCTAssertEqual(effects, ["sync", "location", "changed", "display"])
        let persisted = await routes.current()
        XCTAssertEqual(persisted?.journey?.state, .cancelled)
    }

    func testWidgetRouteChangeDuringAwaitRejectsStaleArrivalWithoutEffects() async throws {
        let (root, route, session) = try fixture()
        let routes = JourneyRouteStore.live(directory: root)
        _ = await routes.begin(session, route.revision, Date(), false)
        let actions = TrackingActions(current: routes.current, cancelJourney: routes.cancel,
            confirmArrival: { origin, destination, revision in
                await SharedStorageExecutor.run {
                    _ = SharedRouteCoordinator.commit(originId: "3", destinationId: "14", manual: true, directory: root)
                }
                return await routes.arrive(origin, destination, revision)
            }, synchronize: { XCTFail("Stale arrival must not publish completion") },
            stopLocation: { _ in XCTFail("Stale arrival must not stop location") },
            endActivity: { _ in XCTFail("Stale arrival must not remove displays") }, changed: {})
        let result = await actions.arrive(originId: "2", destinationId: "3")
        XCTAssertNil(result)
        let persisted = await routes.current()
        XCTAssertEqual(persisted?.destinationId, "14")
        XCTAssertNotEqual(persisted?.journey?.state, .arrived)
    }
}
