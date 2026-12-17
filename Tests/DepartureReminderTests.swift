import Foundation
import XCTest
@testable import PATCOLogic

final class DepartureReminderTests: XCTestCase {
    func testAdjustableLeadTimesAndLegacyStorage() throws {
        let departure = Date(timeIntervalSince1970: 10000)
        let leave = departure.addingTimeInterval(-1800)
        for kind in DepartureReminderPlan.Kind.allCases {
            let plan = DepartureReminderPlan(kind: kind, selectionKey: "trip", origin: "Ashland", destination: "Locust", departure: departure, leaveBy: kind == .leave ? leave : nil)
            let baseline = kind == .leave ? leave : departure
            for minutes in 0...15 {
                let adjusted = plan.withLeadMinutes(minutes)
                XCTAssertEqual(adjusted.fireDate, baseline.addingTimeInterval(-Double(minutes * 60)))
                XCTAssertEqual(adjusted.leaveBy, plan.leaveBy)
                XCTAssertEqual(adjusted.selectionKey, plan.selectionKey)
                XCTAssertEqual(try JSONDecoder().decode(DepartureReminderPlan.self, from: JSONEncoder().encode(adjusted)), adjusted)
                XCTAssertFalse(adjusted.canSchedule(at: adjusted.fireDate))
            }
            XCTAssertEqual(plan.withLeadMinutes(-1).minutesBefore, 0)
            XCTAssertEqual(plan.withLeadMinutes(16).minutesBefore, 15)
            XCTAssertTrue(plan.withLeadMinutes(0).timingText.hasPrefix("At "))
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plan)) as? [String: Any])
            object.removeValue(forKey: "leadMinutes")
            let legacy = try JSONDecoder().decode(DepartureReminderPlan.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertEqual(legacy.minutesBefore, 5)
            XCTAssertEqual(legacy.fireDate, baseline.addingTimeInterval(-300))
        }
    }
    func testReminderDatesAndValidity() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let departure = now.addingTimeInterval(1800)
        let leave = now.addingTimeInterval(900)
        let plan = DepartureReminderPlan(kind: .leave, selectionKey: "trip", origin: "Ashland", destination: "Locust", departure: departure, leaveBy: leave)
        XCTAssertEqual(plan.fireDate, leave.addingTimeInterval(-300))
        XCTAssertTrue(plan.canSchedule(at: now))
        XCTAssertFalse(plan.canSchedule(at: plan.fireDate))
        XCTAssertEqual(try JSONDecoder().decode(DepartureReminderPlan.self, from: JSONEncoder().encode(plan)), plan)
        let scheduled = DepartureReminderPlan(kind: .departure, selectionKey: "trip", origin: "Ashland", destination: "Locust", departure: departure, leaveBy: nil)
        XCTAssertEqual(scheduled.fireDate, departure.addingTimeInterval(-300))
        XCTAssertTrue(scheduled.canSchedule(at: now))
        let missing = DepartureReminderPlan(kind: .leave, selectionKey: "trip", origin: "Ashland", destination: "Locust", departure: departure, leaveBy: nil)
        XCTAssertFalse(missing.canSchedule(at: now))
    }
}
