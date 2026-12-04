import XCTest
@testable import PATCOLogic

final class WidgetInteractiveTimelineTests: XCTestCase {
    func testShortTimelinePreservesDepartureAndExpiryChanges() {
        let now = Date(timeIntervalSince1970: 1800000000)
        let dates = WidgetTimelinePolicy.interactiveEntryDates(now: now,
            departures: [now.addingTimeInterval(20), now.addingTimeInterval(300)],
            expirations: [now.addingTimeInterval(30), now.addingTimeInterval(80)])
        XCTAssertEqual(dates, [0.0, 21, 30, 80, 301, 1800].map { now.addingTimeInterval($0) })
    }

    func testNoServiceStillHasImmediateAndSafeFallbackEntries() {
        let now = Date(timeIntervalSince1970: 1800000000)
        XCTAssertEqual(WidgetTimelinePolicy.interactiveEntryDates(now: now, departures: [], expirations: []),
            [now, now.addingTimeInterval(1800)])
    }

    func testIgnoresPastDatesAndDeduplicatesExpirations() {
        let now = Date(timeIntervalSince1970: 1800000000)
        XCTAssertEqual(WidgetTimelinePolicy.interactiveEntryDates(now: now,
            departures: [now.addingTimeInterval(-60)],
            expirations: [now, now.addingTimeInterval(30), now.addingTimeInterval(30), now.addingTimeInterval(1801)]),
            [now, now.addingTimeInterval(30), now.addingTimeInterval(1800)])
    }

    func testMidnightIsPreservedWithoutMinuteByMinuteEntries() {
        let midnight = PATCOClock.calendar.startOfDay(for: Date(timeIntervalSince1970: 1800000000))
        let now = midnight.addingTimeInterval(-600)
        XCTAssertEqual(WidgetTimelinePolicy.interactiveEntryDates(now: now, departures: [], expirations: []),
            [now, midnight, now.addingTimeInterval(1800)])
    }
}
