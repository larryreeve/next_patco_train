import XCTest
@testable import PATCOLogic

final class WidgetInteractiveTimelineTests: XCTestCase {
    func testInteractiveTimelineKeepsFullDayAndPreciseExpirations() {
        let now = Date(timeIntervalSince1970: 1800000000)
        let departures = [20.0, 300, 3600, 72000].map { now.addingTimeInterval($0) }
        let expirations = [30.0, 80, 30, -1, 90000].map { now.addingTimeInterval($0) }
        let dates = WidgetTimelinePolicy.interactiveEntryDates(now: now, departures: departures, expirations: expirations)
        let expected = WidgetTimelinePolicy.entryDates(now: now, departures: departures)
        XCTAssertEqual(dates, Set(expected + Array(expirations.prefix(2))).sorted())
        for departure in departures { XCTAssertTrue(dates.contains(departure.addingTimeInterval(1))) }
        XCTAssertEqual(dates.last, now.addingTimeInterval(86400))
    }

    func testNoServiceStillCrossesMidnightAndKeepsRecoveryEntries() {
        let midnight = PATCOClock.calendar.startOfDay(for: Date(timeIntervalSince1970: 1800000000))
        let now = midnight.addingTimeInterval(-617)
        let dates = WidgetTimelinePolicy.interactiveEntryDates(now: now, departures: [], expirations: [])
        XCTAssertEqual(dates.first, now)
        XCTAssertTrue(dates.contains(midnight))
        XCTAssertTrue(dates.contains(now.addingTimeInterval(1800 + 1800)))
        XCTAssertEqual(dates.last, now.addingTimeInterval(86400))
    }

    func testLeaveWindowUsesOriginalLocationTime() {
        let now = Date(timeIntervalSince1970: 1800000000)
        let next = WidgetTimelinePolicy.nextRefresh(now: now, hasService: true, hasGuidance: true,
            locationTimestamp: now.addingTimeInterval(-80), leaveBy: now.addingTimeInterval(600))
        XCTAssertEqual(next.date, now.addingTimeInterval(300))
        let stamp = now.addingTimeInterval(-80)
        let deadline = now.addingTimeInterval(600)
        XCTAssertNotNil(WidgetTimelinePolicy.leaveByMessage(deadline: deadline, guidanceTimestamp: stamp,
                                                           at: now.addingTimeInterval(219)))
        XCTAssertNil(WidgetTimelinePolicy.leaveByMessage(deadline: deadline, guidanceTimestamp: stamp,
                                                        at: now.addingTimeInterval(220)))
    }

    func testLeaveDeadlineAdvancesRefreshWithoutRapidPolling() {
        let now = Date(timeIntervalSince1970: 1800000000)
        for (leave, delay) in [(-1,300), (0,300), (299,300), (300,300), (600,300), (900,300),
                               (901,300), (1200,300), (1500,600), (1800,900), (3600,900)] {
            let next = WidgetTimelinePolicy.nextRefresh(now: now, hasService: true, hasGuidance: true,
                locationTimestamp: now, leaveBy: now.addingTimeInterval(Double(leave)))
            XCTAssertEqual(next.date, now.addingTimeInterval(Double(delay)))
        }
    }
}
