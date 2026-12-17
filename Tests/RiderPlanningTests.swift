import Foundation
import XCTest
@testable import PATCOLogic

final class RiderPlanningTests: XCTestCase {
    private let origin = Station(id: "1", code: "A", name: "Ashland", latitude: 39, longitude: -75, zone: "1", url: "")
    private let destination = Station(id: "2", code: "B", name: "Locust", latitude: 39.1, longitude: -75.1, zone: "1", url: "")

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 11) -> Date {
        PATCOClock.calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func departure(_ date: Date, removed: Bool = false, arrivalMinutes: Int = 24) -> Departure {
        let first = StopTime(stopId: origin.id, arrival: "23:00:00", departure: "23:00:00", sequence: 1)
        let second = StopTime(stopId: destination.id, arrival: "23:24:00", departure: "23:24:00", sequence: 2)
        let trip = Trip(id: UUID().uuidString, serviceId: "daily", headsign: "Philadelphia", directionId: 0,
            bikesAllowed: true, wheelchairAccessible: true, stopTimes: [first, second])
        return Departure(trip: trip, origin: origin, destination: destination, originTime: first,
            destinationTime: second, serviceDate: PATCOClock.calendar.startOfDay(for: date),
            departureDate: date, arrivalDate: date.addingTimeInterval(Double(arrivalMinutes) * 60),
            routeSequenceIndex: 0, isSpecialSchedule: false, isRemovedBySpecialSchedule: removed, scheduleAdjustment: nil)
    }

    func testMidnightReturnAndMorningResume() {
        let window = NightServiceWindow(now: date(17, 21))
        let plan = NightServicePlan(departures: [departure(date(17, 23)), departure(date(18, 0, 20)),
            departure(date(18, 4, 30))], window: window)
        XCTAssertEqual(plan.lastBeforeBreak?.departureDate, date(18, 0, 20))
        XCTAssertEqual(plan.resumesAt, date(18, 4, 30))
        XCTAssertEqual(plan.departures.count, 2)
        XCTAssertEqual(NightServiceWindow(now: date(18, 1)).start, window.start)
        XCTAssertNotEqual(NightServiceWindow(now: date(18, 4)).start, window.start)
    }

    func testArriveByChoosesLatestEligibleDeparture() {
        let early = departure(date(17, 8))
        let latest = departure(date(17, 8, 30), arrivalMinutes: 30)
        let late = departure(date(17, 8, 40), arrivalMinutes: 30)
        let removed = departure(date(17, 8, 35), removed: true, arrivalMinutes: 20)
        let result = ArriveByPlanning.matching([early, late, removed, latest], deadline: date(17, 9), now: date(17, 7))
        XCTAssertEqual(result.map(\.id), [latest.id, early.id])
        XCTAssertEqual(ArriveByPlanning.matching(result, deadline: date(17, 9), now: date(17, 8, 15)).map(\.id), [latest.id])
        XCTAssertTrue(ArriveByPlanning.matching(result, deadline: date(17, 7), now: date(17, 6)).isEmpty)
    }

    func testArriveByIncludesPreviousDayDepartureAndRejectsInvalidJourney() {
        let overnight = departure(date(17, 23, 50), arrivalMinutes: 25)
        let invalid = departure(date(18, 0, 5), arrivalMinutes: -1)
        let result = ArriveByPlanning.matching([invalid, overnight], deadline: date(18, 0, 15), now: date(17, 22))
        XCTAssertEqual(result.map(\.id), [overnight.id])
    }

    func testRoundTripReturnMustReverseRouteAndLeaveAfterArrival() {
        let outbound = departure(date(17, 23, 40))
        func returning(at time: Date, removed: Bool = false) -> Departure {
            let train = departure(time, removed: removed)
            return Departure(trip: train.trip, origin: destination, destination: origin,
                originTime: train.originTime, destinationTime: train.destinationTime, serviceDate: train.serviceDate,
                departureDate: time, arrivalDate: train.arrivalDate, routeSequenceIndex: 0,
                isSpecialSchedule: false, isRemovedBySpecialSchedule: removed, scheduleAdjustment: nil)
        }
        let first = returning(at: date(18, 0, 10))
        let next = returning(at: date(18, 1, 10))
        let candidates = [next, departure(date(18, 0, 8)), returning(at: outbound.arrivalDate),
                          returning(at: date(18, 0, 6), removed: true), first, returning(at: date(19, 0))]
        XCTAssertEqual(DepartureTimePlanning.options(candidates, after: date(18, 0), before: date(19, 0),
                                                     returningFrom: outbound).map(\.id), [first.id, next.id])
    }

    func testDeparturesAfterTimeStayOnTheRequestedDay() {
        let atTarget = departure(date(17, 21))
        let beforeMidnight = departure(date(17, 23, 50))
        let input = [departure(date(18, 0)), beforeMidnight, departure(date(17, 21, 15), removed: true),
                     atTarget, departure(date(17, 20, 59))]
        XCTAssertEqual(DepartureTimePlanning.options(input, after: date(17, 21), before: date(18, 0)).map(\.id),
                       [atTarget.id, beforeMidnight.id])
    }

    func testContinuousOvernightServiceDoesNotInventLastTrain() {
        let dates = (18...23).map { date(17, $0) } + (0...8).map { date(18, $0) }
        let plan = NightServicePlan(departures: dates.map { departure($0) }, window: NightServiceWindow(now: date(17, 20)))
        XCTAssertNil(plan.lastBeforeBreak)
        XCTAssertNil(plan.resumesAt)
        XCTAssertEqual(plan.departures.count, 10)
        let late = plan.upcomingOvernightDepartures(at: date(17, 4, 19)).map(\.departureDate)
        XCTAssertEqual(late, Array(dates.dropFirst(4).prefix(8)))
        XCTAssertEqual(plan.upcomingOvernightDepartures(at: date(18, 2, 10)).map(\.departureDate),
                       [date(18, 3), date(18, 4), date(18, 5)])
    }

    func testOvernightListFallsBackToUpcomingEveningTrains() {
        let evening = date(17, 20)
        let plan = NightServicePlan(departures: [departure(evening), departure(date(17, 22), removed: true)],
                                    window: NightServiceWindow(now: date(17, 4, 19)))
        XCTAssertEqual(plan.upcomingOvernightDepartures(at: date(17, 4, 19)).map(\.departureDate), [evening])
        XCTAssertTrue(plan.upcomingOvernightDepartures(at: date(17, 21)).isEmpty)
    }

    func testTruncationDuplicatesAndRemovedDepartures() {
        let window = NightServiceWindow(now: date(17, 20))
        XCTAssertNil(NightServicePlan(departures: [departure(date(17, 23))], window: window).lastBeforeBreak)
        let plan = NightServicePlan(departures: [departure(date(17, 23)), departure(date(17, 23)),
            departure(date(18, 0), removed: true), departure(date(18, 4, 30))], window: window)
        XCTAssertEqual(plan.departures.count, 1)
        XCTAssertEqual(plan.lastBeforeBreak?.departureDate, date(17, 23))
    }

    func testDSTNightUsesLocalDayBoundaries() {
        let spring = NightServiceWindow(now: date(7, 21, month: 3))
        let fall = NightServiceWindow(now: date(31, 21, month: 10))
        XCTAssertEqual(spring.end.timeIntervalSince(spring.start), 9 * 3600)
        XCTAssertEqual(fall.end.timeIntervalSince(fall.start), 11 * 3600)
    }

    func testComparisonIsRouteScopedTimeDifferenceNotTrainIdentity() {
        let regular = [departure(date(17, 20)), departure(date(17, 21)), departure(date(17, 21)), departure(date(18, 0))]
        let special = [departure(date(17, 20, 5)), departure(date(17, 21), arrivalMinutes: 30), departure(date(18, 1))]
        let comparison = RouteScheduleComparison(regular: regular, special: special, day: date(17, 12))
        XCTAssertEqual(comparison.added, [date(17, 20, 5)])
        XCTAssertEqual(comparison.absent, [date(17, 20)])
        XCTAssertEqual(comparison.changedArrivalCount, 1)
        XCTAssertFalse(comparison.summary.contains("canceled"))
        XCTAssertFalse(comparison.summary.contains("moved"))
        let unchanged = RouteScheduleComparison(regular: regular, special: regular, day: date(17, 12))
        XCTAssertTrue(unchanged.summary.contains("match"))
        let noService = RouteScheduleComparison(regular: regular, special: [], day: date(17, 12))
        XCTAssertEqual(noService.absent.count, 2)
    }

    func testReminderIncludesTravelAndBufferAndRejectsPastTime() throws {
        let plan = LastTrainReminderPlan(originID: "1", destinationID: "2", night: date(17, 21),
            departureDate: date(18, 0, 20), travelMinutes: 15, bufferMinutes: 10)
        XCTAssertEqual(plan.reminderDate, date(17, 23, 55))
        XCTAssertTrue(plan.canSchedule(at: date(17, 23, 54)))
        XCTAssertFalse(plan.canSchedule(at: date(17, 23, 55)))
        XCTAssertEqual(try JSONDecoder().decode(LastTrainReminderPlan.self, from: JSONEncoder().encode(plan)), plan)
    }

    func testStoreUsesBoardingStationAndIgnoresSkippedStops() throws {
        let middle = Station(id: "M", code: "M", name: "Middle", latitude: 39.05, longitude: -75.05, zone: "1", url: "")
        let stops = [origin, middle, destination]
        let weekdays = Weekdays(monday: true, tuesday: true, wednesday: true, thursday: true, friday: true, saturday: true, sunday: true)
        let trip = Trip(id: "morning", serviceId: "daily", headsign: "Philadelphia", directionId: 0,
            bikesAllowed: true, wheelchairAccessible: true, stopTimes: zip(stops, ["04:30:00", "04:35:00", "04:40:00"]).enumerated().map {
                StopTime(stopId: $0.element.0.id, arrival: $0.element.1, departure: $0.element.1, sequence: $0.offset + 1)
            })
        func feed(end: String) -> PATCOFeed {
            PATCOFeed(generatedFrom: "test", feed: [:], route: [:], stops: stops,
                calendars: [.init(serviceId: "daily", weekdays: weekdays, startDate: "20260101", endDate: end)],
                calendarDates: [], trips: [trip])
        }
        let store = PATCOScheduleStore(feed: feed(end: "20261231"))
        let special = PATCOSpecialSchedule(title: "Test", serviceDate: date(17, 0),
            sourceURL: URL(string: "https://www.ridepatco.org/test.pdf")!, trips: [
                .init(directionId: 0, stopTimes: ["23:00:00", "23:05:00", "23:10:00"]),
                .init(directionId: 0, stopTimes: ["24:20:00", "", "24:30:00"])
            ])
        store.applySpecialSchedule(special)
        XCTAssertEqual(store.nightService(from: origin, to: destination, now: date(17, 21))?.lastBeforeBreak?.departureDate, date(18, 0, 20))
        XCTAssertEqual(store.nightService(from: middle, to: destination, now: date(17, 21))?.lastBeforeBreak?.departureDate, date(17, 23, 5))
        let changes = try XCTUnwrap(store.routeScheduleComparison(from: middle, to: destination, day: date(17, 12)))
        XCTAssertEqual(changes.added, [date(17, 23, 5)])
        XCTAssertEqual(changes.absent, [date(17, 4, 35)])
        let expired = PATCOScheduleStore(feed: feed(end: "20261117"))
        expired.applySpecialSchedule(special)
        XCTAssertNil(expired.nightService(from: origin, to: destination, now: date(17, 21)), "Must cover the following calendar day")
    }
}
