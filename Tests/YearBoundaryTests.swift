import Foundation
import XCTest
@testable import PATCOLogic

final class YearBoundaryTests: XCTestCase {
    private func instant(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private var day: Date { instant("2026-12-31T05:00:00Z") }
    private var midnight: Date { instant("2027-01-01T05:00:00Z") }
    private let origin = Station(id: "1", code: "A", name: "Origin", latitude: 39, longitude: -75, zone: "1", url: "")
    private let destination = Station(id: "2", code: "B", name: "Destination", latitude: 39.1, longitude: -75, zone: "1", url: "")

    private func feed() -> PATCOFeed {
        PATCOFeed(generatedFrom: "year-boundary", feed: [:], route: [:], stops: [origin, destination], calendars: [],
            calendarDates: [.init(serviceId: "NYE", date: "20261231", exceptionType: 1)],
            trips: [("23:55:00", "24:20:00"), ("24:10:00", "24:35:00")].enumerated().map { index, times in
                Trip(id: "trip-\(index)", serviceId: "NYE", headsign: "Destination", directionId: 0,
                     bikesAllowed: true, wheelchairAccessible: true,
                     stopTimes: [.init(stopId: "1", arrival: times.0, departure: times.0, sequence: 1),
                                 .init(stopId: "2", arrival: times.1, departure: times.1, sequence: 2)])
            })
    }

    func testOvernightServiceRetainsPriorYearServiceDayAndSortsByInstant() async throws {
        let store = PATCOScheduleStore(feed: feed())
        let departures = store.departures(from: origin, to: destination, after: midnight.addingTimeInterval(-600), limit: nil)
        XCTAssertEqual(departures.map(\.departureDate), [midnight.addingTimeInterval(-300), midnight.addingTimeInterval(600)])
        XCTAssertEqual(departures.map(\.serviceDate), [day, day])
        XCTAssertTrue(departures.allSatisfy { $0.arrivalDate.timeIntervalSince($0.departureDate) == 1500 })
        XCTAssertEqual(store.departures(from: origin, to: destination, after: midnight, limit: nil).count, 1)
        for special in [false, true] {
            XCTAssertEqual(PATCOScheduleStore.scheduleDate(serviceDate: day, timeString: "24:10:00",
                isSpecialSchedule: special), midnight.addingTimeInterval(600))
        }
    }

    func testNewYearSpecialScheduleOverridesPriorServiceDayCarryover() {
        let store = PATCOScheduleStore(feed: feed())
        store.applySpecialSchedules([.init(title: "New Year", serviceDate: midnight,
            sourceURL: URL(string: "https://example.com/2027-01-01.pdf")!,
            trips: [.init(directionId: 0, stopTimes: ["00:15:00", "00:40:00"])])])
        let departures = store.departures(from: origin, to: destination, after: midnight, limit: nil)
        XCTAssertEqual(departures.count, 1)
        XCTAssertEqual(departures.first?.departureDate, midnight.addingTimeInterval(900))
        XCTAssertTrue(departures.first?.isSpecialSchedule == true)
        XCTAssertEqual(store.specialSchedule(on: midnight)?.serviceDate, midnight)
        XCTAssertNil(store.specialSchedule(on: day))
    }

    func testSpecialScheduleLinksUseExplicitYearNotDeviceCurrentYear() {
        let html = """
        <a href="TW_2026-12-31.pdf">Thursday, December 31, 2026</a>
        <a href="TW_2027-01-01.pdf">Friday, January 1, 2027</a>
        <a href="unknown.pdf">1/1</a>
        """
        let links = PATCOSpecialScheduleLoader.specialScheduleLinks(from: html,
            baseURL: URL(string: "https://example.com/")!, calendar: PATCOClock.calendar)
        XCTAssertEqual(links.map(\.date), [day, midnight])
        XCTAssertEqual(links.count, 2, "Do not guess a year for an undated link")
    }

    func testWidgetsAndSpokenLabelsAdvanceAtNewYearMidnight() {
        let before = midnight.addingTimeInterval(-60)
        let departure = midnight.addingTimeInterval(600)
        XCTAssertEqual(WidgetDepartureDay.label(for: departure, relativeTo: before,
            timeZone: PATCOClock.calendar.timeZone), "Tomorrow")
        XCTAssertNil(WidgetDepartureDay.label(for: departure, relativeTo: midnight,
            timeZone: PATCOClock.calendar.timeZone))
        XCTAssertTrue(PATCOClock.accessibleTimeText(departure, now: before).hasPrefix("Tomorrow"))
        XCTAssertTrue(PATCOClock.accessibleTimeText(departure, now: midnight).hasPrefix("Today"))
        let dates = WidgetTimelinePolicy.entryDates(now: before, departures: [departure])
        XCTAssertTrue(dates.contains(midnight))
        XCTAssertTrue(dates.contains(departure.addingTimeInterval(1)))
        XCTAssertEqual(dates, dates.sorted())
    }

    func testHolidayExceptionsContributeToFeedValidityButCancellationsDoNot() {
        let base = feed()
        let holidays = PATCOFeed(generatedFrom: base.generatedFrom, feed: base.feed, route: base.route,
            stops: base.stops, calendars: base.calendars,
            calendarDates: base.calendarDates + [
                .init(serviceId: "NYE", date: "20270101", exceptionType: 1),
                .init(serviceId: "NYE", date: "20270102", exceptionType: 2),
                .init(serviceId: "unused", date: "20280101", exceptionType: 1)], trips: base.trips)
        XCTAssertEqual(holidays.startDate, "20261231")
        XCTAssertEqual(holidays.endDate, "20270101")
        XCTAssertFalse(holidays.isExpired(on: midnight))
        XCTAssertFalse(holidays.isExpired(on: midnight.addingTimeInterval(86399)))
        XCTAssertTrue(holidays.isExpired(on: midnight.addingTimeInterval(86400)))
        XCTAssertEqual(base.endDate, "20261231", "Exception-only timetables still have a validity range")
    }

    @MainActor
    func testTrackingSurvivesNewYearAndRelaunch() async throws {
        let name = "year-tracking-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        var now = midnight.addingTimeInterval(-300)
        _ = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "1", destinationId: "2", manual: true,
            now: now, directory: directory))
        let routes = JourneyRouteStore.live(directory: directory)
        let session = JourneyProgressSession(key: "nye", deepLink:
            "patconext://departure?origin=1&destination=2&departure=\(now.timeIntervalSince1970)",
            originName: "Origin", destinationName: "Destination", departure: now,
            arrival: midnight.addingTimeInterval(1200), stops: [.init(name: "Destination", arrival: midnight.addingTimeInterval(1200))])
        let store = TripProgressStore(defaults: defaults, routes: routes, now: { now })
        await store.begin(session)
        now = midnight.addingTimeInterval(60)
        await store.synchronize()
        XCTAssertEqual(store.session?.state, .tracking)
        let restored = TripProgressStore(defaults: defaults, routes: routes, now: { now })
        await restored.synchronize()
        XCTAssertEqual(restored.session, store.session)
        XCTAssertEqual(restored.session?.stops.first?.arrival, midnight.addingTimeInterval(1200))
        XCTAssertGreaterThan(ScheduledTripExpiration.deadline(arrivalDate: session.arrival), now)
    }
}
