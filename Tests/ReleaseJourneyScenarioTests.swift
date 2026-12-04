import CoreLocation
import Foundation
import XCTest
@testable import PATCOLogic

final class ReleaseJourneyScenarioTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-11-25T12:00:00Z")!

    private func store() throws -> PATCOScheduleStore {
        let data = try Data(contentsOf: URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json"))
        return PATCOScheduleStore(feed: try JSONDecoder().decode(PATCOFeed.self, from: data))
    }

    private func directory() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testEveryStationPairProducesConsistentOfflineWidgetDepartures() throws {
        let store = try store()
        let root = directory()
        for origin in store.stations {
            for destination in store.stations where destination.id != origin.id {
                let label = "\(origin.name) -> \(destination.name)"
                let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: origin.id,
                    destinationId: destination.id, manual: true, now: now, directory: root), label)
                let snapshot = try XCTUnwrap(SharedTripState.update(store: store, routeRevision: route.revision,
                    location: nil, locationAllowed: false, now: now, directory: root)?.snapshot, label)
                XCTAssertFalse(snapshot.departures.isEmpty, label)
                XCTAssertNil(snapshot.guidance, label)
                XCTAssertEqual(snapshot.origin.id, origin.id, label)
                XCTAssertEqual(snapshot.destination.id, destination.id, label)
                XCTAssertTrue(snapshot.departures.allSatisfy {
                    $0.origin.id == origin.id && $0.destination.id == destination.id
                        && $0.arrivalDate >= $0.departureDate && $0.departureDate >= self.now
                }, label)
                let home = WidgetDepartureSelection.select(snapshot.upcoming(at: now), limit: 5)
                let lock = WidgetDepartureSelection.select(snapshot.upcoming(at: now), limit: 3)
                XCTAssertEqual(Array(home.prefix(3)).map(\.id), lock.map(\.id), label)
                let restored = try XCTUnwrap(SharedTripState.current(directory: root), label)
                XCTAssertEqual(restored.departures.map(\.id), snapshot.departures.map(\.id), label)
            }
        }
    }

    func testSeededAppWidgetInterleavingsRejectObsoleteResults() throws {
        let store = try store()
        // Fixed seeds make every failure reproducible; each step names its seed and index.
        for seed in 1...12 {
            let root = directory()
            var random = UInt64(seed)
            var route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "2", destinationId: "14",
                manual: true, now: now, directory: root))
            var staleRevisions: [Int] = []
            for step in 0..<60 {
                random = random &* 6364136223846793005 &+ 1442695040888963407
                let action = Int((random >> 32) % 4)
                let date = now.addingTimeInterval(Double(step + 1))
                let context = "seed=\(seed), step=\(step), action=\(action)"
                if action == 0 {
                    staleRevisions.append(route.revision)
                    route = try XCTUnwrap(SharedRouteCoordinator.reverse(expectedRevision: route.revision,
                        now: date, directory: root), context)
                    XCTAssertNil(SharedTripState.current(directory: root), context)
                } else if action == 1, let stale = staleRevisions.first {
                    XCTAssertNil(SharedTripState.update(store: store, routeRevision: stale,
                        location: nil, now: date, directory: root), context)
                    _ = SharedRouteCoordinator.reverse(expectedRevision: stale, now: date, directory: root)
                } else {
                    let snapshot = try XCTUnwrap(SharedTripState.update(store: store, routeRevision: route.revision,
                        location: nil, locationAllowed: false, now: date, directory: root)?.snapshot, context)
                    XCTAssertEqual(snapshot.routeRevision, route.revision, context)
                    XCTAssertEqual(snapshot.origin.id, route.originId, context)
                    XCTAssertEqual(snapshot.destination.id, route.destinationId, context)
                    XCTAssertTrue(snapshot.upcoming(at: date).allSatisfy { $0.departureDate >= date }, context)
                }
                let relaunched = try XCTUnwrap(SharedRouteCoordinator.current(directory: root), context)
                XCTAssertEqual(relaunched.revision, route.revision, context)
                XCTAssertEqual(relaunched.originId, route.originId, context)
                XCTAssertEqual(relaunched.destinationId, route.destinationId, context)
            }
        }
    }

    func testDamagedWidgetSnapshotRecoversWithoutChangingSavedRoute() throws {
        let store = try store()
        let root = directory()
        let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "2", destinationId: "14",
            manual: true, now: now, directory: root))
        _ = SharedTripState.update(store: store, routeRevision: route.revision, location: nil, now: now, directory: root)
        for data in [Data(), Data("{incomplete".utf8), Data("{\"schema\":999}".utf8)] {
            try data.write(to: root.appendingPathComponent("trip-state.json"), options: .atomic)
            XCTAssertNil(SharedTripState.current(directory: root))
            let recovered = try XCTUnwrap(SharedTripState.update(store: store, routeRevision: route.revision,
                location: nil, locationAllowed: false, now: now, directory: root)?.snapshot)
            XCTAssertFalse(recovered.departures.isEmpty)
            XCTAssertEqual(SharedRouteCoordinator.current(directory: root), route)
        }
    }

    func testWidgetFutureEntriesNeverOfferDepartedTrainsOrExpiredGuidance() throws {
        let store = try store()
        let root = directory()
        let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "2", destinationId: "14",
            manual: true, now: now, directory: root))
        let snapshot = try XCTUnwrap(SharedTripState.update(store: store, routeRevision: route.revision,
            location: nil, locationAllowed: false, now: now, directory: root)?.snapshot)
        let dates = WidgetTimelinePolicy.entryDates(now: now, departures: snapshot.departures.map(\.departureDate),
                                                   guidanceExpiration: now.addingTimeInterval(181))
        XCTAssertEqual(dates, dates.sorted())
        XCTAssertEqual(Set(dates).count, dates.count)
        for date in dates {
            let upcoming = snapshot.upcoming(at: date)
            XCTAssertTrue(upcoming.allSatisfy { $0.departureDate >= date })
            for departure in upcoming.prefix(3) {
                XCTAssertNil(snapshot.catchResult(for: departure, at: date), "Offline schedules cannot invent catchability")
            }
        }
        XCTAssertTrue(WidgetPreparationPolicy.requiresRefresh(preparedAt: now, entryDate: try XCTUnwrap(dates.last)))
    }
}
