#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import CoreLocation
import Foundation
import XCTest

final class UndergroundSkippedStopTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func fix(_ station: Station, time: Double, north: Double = 0, east: Double = 0,
                     accuracy: Double = 1414, speed: Double = -1) -> CLLocation {
        CLLocation(coordinate: .init(latitude: station.latitude + north / 111_195,
            longitude: station.longitude + east / (111_195 * cos(station.latitude * .pi / 180))),
            altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 1, course: -1,
            speed: speed, timestamp: base.addingTimeInterval(time))
    }

    private func observe(_ progress: inout TripLocationProgress, _ reading: CLLocation,
                         route: [Station], scheduled: [String: Date], age: Double = 0) {
        progress.observe(reading, stations: route, geometry: nil, departure: base,
                         arrival: base.addingTimeInterval(1200), now: reading.timestamp.addingTimeInterval(age),
                         stationArrivals: scheduled)
    }

    private func roundTrip(_ progress: TripLocationProgress) throws -> TripLocationProgress {
        try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(progress))
    }

    func testLocustEstimateBackfillsMissedNinthAndTenth() throws {
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let route = try (11...14).map { code in try XCTUnwrap(feed.stops.first { $0.code == String(code) }) }
        let scheduled = Dictionary(uniqueKeysWithValues: zip(route, [0.0, 120, 180, 240]).map {
            ($0.0.id, base.addingTimeInterval($0.1))
        })
        var progress = TripLocationProgress()
        // Seed 8th and Market with estimated rather than precise evidence.
        for time in [0.0, 8, 16] {
            observe(&progress, fix(route[0], time: time), route: route, scheduled: scheduled)
        }
        XCTAssertEqual(progress.arrivalAnchorStationId, route[0].id)
        // Match the 141 m distance and 16-second gap from the report. The direction
        // of the offset is synthetic because the logs did not include coordinates.
        let first = fix(route[2], time: 157, east: 141)
        let margin = first.distance(from: route[1].location) - first.distance(from: route[2].location)
        XCTAssertTrue((75..<150).contains(margin), "Exercise the formerly rejected ambiguity")
        observe(&progress, first, route: route, scheduled: scheduled)
        XCTAssertFalse(progress.completedStationIds.contains(route[1].id))
        XCTAssertFalse(progress.completedStationIds.contains(route[2].id))
        XCTAssertTrue(progress.undergroundStatus?.contains("1 skipped stop(s); 1 reading(s)") == true)
        progress = try roundTrip(progress)
        observe(&progress, fix(route[2], time: 173, east: 141), route: route, scheduled: scheduled)
        XCTAssertTrue(progress.completedStationIds.contains(route[1].id))
        XCTAssertTrue(progress.completedStationIds.contains(route[2].id))
        XCTAssertTrue(progress.detectedStationIds.isEmpty)
        XCTAssertEqual(progress.arrivalAnchorStationId, route[2].id)
        XCTAssertNil(progress.observedDepartureTimes)
        XCTAssertFalse(progress.completedStationIds.contains(route[3].id))
        XCTAssertTrue(progress.undergroundStatus?.contains("station progress estimated; route sequence") == true)
        XCTAssertEqual(try roundTrip(progress), progress)
    }

    func testSkippedStopAmbiguitySafeguardsInBothDirections() throws {
        for reversed in [false, true] {
            let stations = (0..<6).map { index in
                Station(id: "\(index)", code: String(8 + index), name: "Station \(index)",
                        latitude: 40 + Double(index) * 400 / 111_195, longitude: -75, zone: "6", url: "")
            }
            let route = reversed ? Array(stations.reversed()) : stations
            let direction = reversed ? -1.0 : 1.0
            for scenario in ["one skipped", "two skipped", "too many skipped", "ahead competitor", "midpoint",
                             "outside", "old anchor", "no anchor", "surface gap", "destination",
                             "duplicate", "out of order", "stale", "future", "fast", "inaccurate",
                             "short span", "long gap", "inconsistent positions", "conflicting station", "no timing"] {
                var ordered = route
                if scenario == "surface gap" {
                    let stop = ordered[1]
                    ordered[1] = Station(id: stop.id, code: "2", name: stop.name,
                        latitude: stop.latitude, longitude: stop.longitude, zone: "1", url: "")
                }
                let scheduled = scenario == "no timing" ? [:] : Dictionary(uniqueKeysWithValues:
                    ordered.enumerated().map { ($0.element.id, base.addingTimeInterval(Double($0.offset) * 60)) })
                let target = scenario == "two skipped" ? 3 : scenario == "too many skipped" ? 4
                    : scenario == "destination" ? 5 : 2
                var progress = TripLocationProgress()
                if scenario != "no anchor" {
                    let anchorIndex = scenario == "destination" ? target - 2 : 0
                    observe(&progress, fix(ordered[anchorIndex], time: 0, accuracy: 5, speed: 0), route: ordered, scheduled: scheduled)
                }
                let start = scenario == "old anchor" ? 181.0 : 100
                let north = direction * (scenario == "ahead competitor" ? 140 : scenario == "midpoint" ? -200
                    : scenario == "outside" ? 0 : -140)
                let east = scenario == "outside" ? 200.0 : scenario == "inconsistent positions" ? 50 : 0
                let accuracy = scenario == "inaccurate" ? 2001.0 : 1414
                let speed = scenario == "fast" ? 10.0 : -1
                let age = scenario == "stale" ? 16.0 : scenario == "future" ? -1 : 0
                observe(&progress, fix(ordered[target], time: start, north: north, east: east,
                                      accuracy: accuracy, speed: speed), route: ordered, scheduled: scheduled, age: age)
                XCTAssertFalse(progress.completedStationIds.contains(ordered[target].id), "One reading: \(scenario)")
                progress = try roundTrip(progress)
                if scenario == "conflicting station" {
                    observe(&progress, fix(ordered[1], time: start + 2), route: ordered, scheduled: scheduled)
                }
                let gap = scenario == "duplicate" ? 0.0 : scenario == "out of order" ? -1
                    : scenario == "short span" ? 4 : scenario == "long gap" ? 61 : 16
                observe(&progress, fix(ordered[target], time: start + gap, north: north,
                                      east: scenario == "inconsistent positions" ? -50 : east,
                                      accuracy: accuracy, speed: speed), route: ordered, scheduled: scheduled, age: age)
                let accepted = scenario == "one skipped" || scenario == "two skipped"
                XCTAssertEqual(progress.completedStationIds.contains(ordered[target].id), accepted,
                               "\(scenario), reversed \(reversed)")
                if accepted {
                    XCTAssertTrue(ordered[...target].allSatisfy { progress.completedStationIds.contains($0.id) })
                }
                XCTAssertFalse(progress.detectedStationIds.contains(ordered[target].id))
                XCTAssertNil(progress.observedDepartureTimes)
                XCTAssertFalse(progress.completedStationIds.contains(ordered.last!.id))
            }
        }
    }
}
