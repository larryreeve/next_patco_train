import CoreLocation
import Foundation
import XCTest
@testable import PATCOLogic

final class UndergroundPresenceTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func fix(_ meters: Double, _ time: Double, speed: Double = -1) -> CLLocation {
        CLLocation(coordinate: .init(latitude: 40 + meters / 111_195, longitude: -75),
                   altitude: 0, horizontalAccuracy: 1414, verticalAccuracy: 1,
                   course: -1, speed: speed, timestamp: base.addingTimeInterval(time))
    }

    func testTemporaryStationDoesNotArriveWhileMovingAway() {
        for speed in [-1.0, 8] {
            var evidence = UndergroundDepartureEvidence()
            func observe(_ distance: Double, _ time: Double, reliable: Bool = false) -> String? {
                let reading = fix(distance, time, speed: time >= 20 ? speed : -1)
                return evidence.observe(route: ["a", "b", "c"], stationId: reliable ? "a" : "b",
                    reliable: reliable, underground: true, distance: distance, otherDistance: 500,
                    location: reading, journeyActive: true, now: reading.timestamp)
            }
            XCTAssertNil(observe(0, 0, reliable: true))
            XCTAssertNil(observe(40, 10))
            XCTAssertNil(observe(45, 15))
            XCTAssertNil(observe(100, 20))
            XCTAssertNil(observe(100, 25))
            XCTAssertNil(observe(100, 35), "Repeated lagging positions must not resurrect presence")
        }
    }

    func testConsistentStationReadingsStillAllowEstimate() {
        var evidence = UndergroundDepartureEvidence()
        for time in [0.0, 10, 15, 20] {
            let reading = fix(40, time)
            let result = evidence.observe(route: ["a", "b", "c"], stationId: time == 0 ? "a" : "b",
                reliable: time == 0, underground: true, distance: 40, otherDistance: 500,
                location: reading, journeyActive: true, now: reading.timestamp)
            XCTAssertEqual(result, time == 20 ? "b" : nil)
        }
    }

    func testProgressRetainedButPresenceRemovedAfterDepartureAndRestore() throws {
        let stations = (0..<4).map { index in
            Station(id: String(index), code: String(10 + index), name: "Stop \(index)",
                    latitude: 40 + Double(index) * 500 / 111_195, longitude: -75, zone: "6", url: "")
        }
        let schedule = Dictionary(uniqueKeysWithValues: stations.enumerated().map {
            ($0.element.id, base.addingTimeInterval(Double($0.offset) * 120))
        })
        var progress = TripLocationProgress()
        func observe(_ meters: Double, _ time: Double) {
            let reading = fix(meters, time)
            progress.observe(reading, stations: stations, geometry: nil,
                departure: base.addingTimeInterval(-60), arrival: base.addingTimeInterval(600),
                now: reading.timestamp, stationArrivals: schedule)
        }
        for time in [0.0, 6, 16] { observe(20, time) }
        XCTAssertNotNil(progress.estimatedNearbyStation(stations: stations, now: base.addingTimeInterval(16)))
        XCTAssertNil(progress.estimatedNearbyStation(stations: stations, now: base.addingTimeInterval(32)),
                     "Old observations must not be presented as current presence")
        let anchor = progress.arrivalAnchorAt
        observe(100, 22)
        XCTAssertTrue(progress.completedStationIds.contains("0"))
        XCTAssertNil(progress.estimatedNearbyStation(stations: stations, now: base.addingTimeInterval(22)))
        progress = try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(progress))
        for time in [28.0, 34, 40] { observe(100, time) }
        XCTAssertNil(progress.estimatedNearbyStation(stations: stations, now: base.addingTimeInterval(40)))
        XCTAssertEqual(progress.arrivalAnchorAt, anchor)
        XCTAssertTrue(progress.detectedStationIds.isEmpty)
    }
}
