import Foundation
import XCTest
@testable import PATCOLogic

final class PinnedDepartureTests: XCTestCase {
    func testRetiredSelectionClearsWithoutRemovingReminders() throws {
        let suite = "pinned-train.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("old train".utf8), forKey: RetiredDepartureSelection.key)
        defaults.set(Data("reminder".utf8), forKey: "departureReminders.v1")
        RetiredDepartureSelection.clear(defaults: defaults)
        RetiredDepartureSelection.clear(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: RetiredDepartureSelection.key))
        XCTAssertEqual(defaults.data(forKey: "departureReminders.v1"), Data("reminder".utf8))
    }
}
