#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import XCTest
import Foundation

struct EarlierDeparturesCheck {
    static func run() throws {
        let now = Date(timeIntervalSince1970: 1_791_460_000)
        XCTAssertTrue(EarlierDeparturesPolicy.shouldDisplay(departureDate: now, isViewingToday: true, now: now))
        for elapsed in [0.001, 60, 299, 300] {
            XCTAssertTrue(EarlierDeparturesPolicy.shouldDisplay(departureDate: now, isViewingToday: true,
                                                               now: now.addingTimeInterval(elapsed)))
        }
        XCTAssertFalse(EarlierDeparturesPolicy.shouldDisplay(departureDate: now, isViewingToday: true,
                                                            now: now.addingTimeInterval(300.001)))
        XCTAssertTrue(EarlierDeparturesPolicy.shouldDisplay(departureDate: now.addingTimeInterval(-86400),
                                                          isViewingToday: false, now: now))
        let app = try SourceInspection.home()
        let rows = app.components(separatedBy: "private func departureRows(at now: Date,")[1]
            .components(separatedBy: "private var laterDeparturesDivider")[0]
        XCTAssertTrue(rows.contains("ForEach(Array(departures.enumerated()), id: \\.element.id)"),
                      "Rows must keep departure identity when reachability or the schedule updates")
        let list = app.components(separatedBy: "struct HomeDeparturesSection: View")[1]
            .components(separatedBy: "private func departureRows")[0]
        XCTAssertTrue(list.contains("let departures = model.reachability.visibleDepartures(at: now)"))
        XCTAssertTrue(list.contains("decision?.listCatchStatus(for: $0, at: now)"))
        XCTAssertTrue(list.contains("departuresHeader(at: now)") &&
                      list.contains("departureRows(at: now, departures: departures, statuses: statuses"))
        XCTAssertFalse(rows.contains("Recently scheduled"), "Keep recent trains in the same card as upcoming trains")
        XCTAssertTrue(rows.contains("DepartureRow(") && rows.contains("showsTimingGuidance || departure.departureDate < now"))
        let mode = app.components(separatedBy: "func currentReachabilityMode(at now: Date)")[1]
            .components(separatedBy: "private var sheetContent")[0]
        XCTAssertTrue(mode.contains("let departures = visibleDepartures(at: now)"))

        let data = try Data(contentsOf: URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json"))
        let store = PATCOScheduleStore(feed: try JSONDecoder().decode(PATCOFeed.self, from: data))
        let origin = store.stations.first { $0.name == "Ashland" }!
        let destination = store.stations.first { $0.name == "15/16th and Locust" }!
        let start = try XCTUnwrap(PATCOClock.calendar.date(byAdding: .day, value: -7, to: XCTUnwrap(store.feed?.serviceEndDate)))
        let base = try XCTUnwrap(store.departures(from: origin, to: destination, after: start, limit: 1).first)
        for elapsed in [1.0, 180, 300, 301] {
            let refreshTime = base.departureDate.addingTimeInterval(elapsed)
            let refreshed = store.departures(from: origin, to: destination,
                after: EarlierDeparturesPolicy.earliestDeparture(at: refreshTime), limit: nil)
            XCTAssertEqual(refreshed.contains { $0.trip.id == base.trip.id && $0.departureDate == base.departureDate }, elapsed <= 300,
                           "The grace window must survive a fresh schedule query")
        }
        let midnight = start.addingTimeInterval(60)
        XCTAssertTrue(EarlierDeparturesPolicy.shouldDisplay(departureDate: start.addingTimeInterval(-60),
                                                          isViewingToday: true, now: midnight),
                      "Recent departures remain selectable across midnight")
        XCTAssertTrue(app.contains("after: EarlierDeparturesPolicy.earliestDeparture(at: now)"))
        let departures = [-301.0, 540, 1140, 1740, 2580].map { offset in
            Departure(trip: base.trip, origin: origin, destination: destination,
                originTime: base.originTime, destinationTime: base.destinationTime, serviceDate: now,
                departureDate: now.addingTimeInterval(offset), arrivalDate: now.addingTimeInterval(offset + 1440),
                routeSequenceIndex: 0, isSpecialSchedule: false, isRemovedBySpecialSchedule: false, scheduleAdjustment: nil)
        }
        let trip = SharedTripState.Snapshot(schema: 1, routeRevision: 1, origin: origin, destination: destination,
            preparedAt: now.addingTimeInterval(-10), departures: departures, scheduleVersion: nil,
            scheduleExpired: false, scheduleExpiresAt: nil, specialSchedules: [],
            guidance: .init(location: .init(latitude: origin.latitude + 0.01, longitude: origin.longitude,
                horizontalAccuracy: 5, timestamp: now), mode: .driving, travelMinutes: 25,
                estimateSource: "Maps estimate", estimateFetchedAt: now), lastBroadcastAt: now)
        for elapsed in [0.0, 1, 29] {
            let renderTime = now.addingTimeInterval(elapsed)
            let visible = EarlierDeparturesPolicy.visibleDepartures(departures, isViewingToday: true, now: renderTime)
            XCTAssertTrue(trip.catchResult(for: departures[0], at: renderTime) == nil)
            let results = visible.map { trip.catchResult(for: $0, at: renderTime) }
            XCTAssertTrue(results.first!!.mode == .driving, "Header mode survives the expired cached first departure")
            XCTAssertTrue(results[2]?.status == .tight && results[3]?.status == .comfortable)
            XCTAssertEqual(visible.map(\.id), departures.dropFirst().map(\.id), "Keep all upcoming trains in order")
            XCTAssertFalse(rows.contains("showsEarlierDepartures"))
        }
        func guidance(age: TimeInterval = 0, locationAge: TimeInterval = 0,
                      accuracy: Double = 15, source: String = "Maps estimate") -> SharedTripState.Guidance {
            SharedTripState.Guidance(
                location: .init(latitude: 39.86, longitude: -75.01,
                                horizontalAccuracy: accuracy, timestamp: now.addingTimeInterval(-locationAge)),
                mode: .driving, travelMinutes: 21, estimateSource: source,
                estimateFetchedAt: now.addingTimeInterval(-age))
        }
        let today = guidance(age: 30)
        XCTAssertTrue(today.hasFreshMapsEstimate(at: now))
        XCTAssertTrue(!guidance(age: 300).hasFreshMapsEstimate(at: now))
        XCTAssertTrue(!guidance(age: -1).hasFreshMapsEstimate(at: now))
        XCTAssertTrue(!guidance(locationAge: 181).hasFreshMapsEstimate(at: now))
        XCTAssertTrue(!guidance(accuracy: 151).hasFreshMapsEstimate(at: now))
        XCTAssertTrue(!guidance(source: "Distance-based fallback").hasFreshMapsEstimate(at: now))

        let encoded = try JSONEncoder().encode(today)
        var legacy = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        legacy.removeValue(forKey: "estimateFetchedAt")
        let decoded = try JSONDecoder().decode(SharedTripState.Guidance.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertTrue(!decoded.hasFreshMapsEstimate(at: now), "Legacy snapshots decode but cannot hide trains without freshness evidence")
        print("Earlier departures checks passed: date return, snapshot freshness, legacy decoding and conservative grouping")
    }
}
