import Foundation
import XCTest
@testable import PATCOLogic

final class SavedRouteStationTimeTests: XCTestCase {
    func testLegacyRoutesKeepExistingDefaults() throws {
        let data = try JSONSerialization.data(withJSONObject: ["id": UUID().uuidString, "name": "Work", "originId": "2", "destinationId": "14"])
        let route = try JSONDecoder().decode(SavedRoute.self, from: data)
        XCTAssertEqual(route.drivingMinutes, 3)
        XCTAssertEqual(route.walkingMinutes, 2)
    }

    func testTotalsPersistPerDirectionAndDeletionRestoresDefaults() throws {
        let suite = "station-time-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedRouteStore(defaults: defaults)
        let id = UUID()
        XCTAssertTrue(store.save(id: id, name: "Work", originId: "2", destinationId: "14", drivingMinutes: 5, walkingMinutes: 4))
        XCTAssertEqual(SharedRouteStationTime.minutes(origin: "2", destination: "14", driving: true, defaults: defaults), 5)
        XCTAssertEqual(SharedRouteStationTime.minutes(origin: "2", destination: "14", driving: false, defaults: defaults), 4)
        XCTAssertEqual(SharedRouteStationTime.minutes(origin: "14", destination: "2", driving: true, defaults: defaults), 3)
        XCTAssertTrue(store.save(id: id, name: "Office", originId: "2", destinationId: "14"))
        let restored = SavedRouteStore(defaults: defaults)
        XCTAssertEqual(restored.routes.first?.drivingMinutes, 5)
        XCTAssertEqual(restored.routes.first?.walkingMinutes, 4)
        XCTAssertFalse(store.save(id: id, name: "Office", originId: "2", destinationId: "14", drivingMinutes: 31))
        store.delete(id: id)
        XCTAssertEqual(SharedRouteStationTime.minutes(origin: "2", destination: "14", driving: false, defaults: defaults), 2)
    }
}
