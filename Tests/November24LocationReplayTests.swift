import CoreLocation
import Foundation
import XCTest
@testable import PATCOLogic

final class SafetyFixContinuityTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    func testConflictingStationAndDirectionRequireDistinctFixes() {
        var display = SafetyLocationDisplay()
        func input(_ text: String, _ second: Double) -> String? {
            display.observe(.init(text: text, timestamp: start.addingTimeInterval(second)))
        }
        XCTAssertEqual(input("Eastbound", 0), "Eastbound")
        XCTAssertNil(input("Westbound", 1))
        XCTAssertNil(input("Westbound", 1))
        XCTAssertNil(input("Eastbound", 2))
        XCTAssertEqual(input("Eastbound", 2.5), "Eastbound")
        XCTAssertNil(input("At Franklin Square", 3))
        XCTAssertNil(display.observe(nil))
        XCTAssertNil(input("At Franklin Square", 4))
        XCTAssertEqual(input("At Franklin Square", 5), "At Franklin Square")
        XCTAssertNil(input("Eastbound", 2))
    }

    func testBriefDropoutsDoNotFlashThePreviousEstimate() {
        var display = SafetyLocationDisplay()
        func fix(_ second: Double) -> String? {
            display.observe(.init(text: "Eastbound", timestamp: start.addingTimeInterval(second)))
        }
        XCTAssertEqual(fix(0), "Eastbound")
        XCTAssertNil(display.observe(nil))
        XCTAssertNil(fix(0))
        XCTAssertNil(fix(1))
        XCTAssertNil(fix(1))
        XCTAssertNil(display.observe(nil))
        XCTAssertNil(fix(2))
        XCTAssertEqual(fix(3), "Eastbound")
        XCTAssertEqual(fix(3), "Eastbound")
    }

    func testRepeatedTunnelLossAndRecovery() {
        var display = SafetyLocationDisplay()
        var history = SafetyFixContinuity()
        for second in [0.0, 20, 40] {
            let good = fix(second)
            history.observe(good)
            XCTAssertNotNil(display.observe(.init(text: "Eastbound", timestamp: good.timestamp)))
            let poor = fix(second + 1, accuracy: 100)
            history.observe(poor)
            XCTAssertNotNil(history.fallback(after: poor, at: good.timestamp.addingTimeInterval(5)))
            XCTAssertNil(history.fallback(after: poor, at: good.timestamp.addingTimeInterval(6)))
            XCTAssertNil(display.observe(nil))
        }
    }

    private func fix(_ seconds: Double, speed: Double = 12, course: Double = 90,
                     accuracy: Double = 5, latitude: Double = 39.95) -> CLLocation {
        CLLocation(coordinate: .init(latitude: latitude, longitude: -75.15),
                   altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 1,
                   course: course, courseAccuracy: course < 0 ? -1 : 3,
                   speed: speed, speedAccuracy: speed < 0 ? -1 : 0.2,
                   timestamp: start.addingTimeInterval(seconds))
    }

    func testDropoutsNeverRenewAnchor() {
        var history = SafetyFixContinuity()
        history.observe(fix(0))
        history.observe(fix(1, accuracy: 100))
        let latest = fix(4, speed: -1, course: -1)
        history.observe(latest)
        XCTAssertEqual(history.fallback(after: latest, at: latest.timestamp)?.timestamp, start)
        XCTAssertNil(history.fallback(after: latest, at: start.addingTimeInterval(5.1)))
    }

    func testContradictionsDiscardAnchor() {
        for reading in [fix(1, speed: 0, accuracy: 80), fix(1, speed: -1, course: 270),
                        fix(1, speed: -1, latitude: 40)] {
            var history = SafetyFixContinuity()
            history.observe(fix(0))
            history.observe(reading)
            XCTAssertNil(history.anchor)
        }
    }

    func testStationaryDropoutAndRecovery() {
        var history = SafetyFixContinuity()
        history.observe(fix(0, speed: 0, course: -1))
        let missing = fix(1, speed: -1, course: -1)
        history.observe(missing)
        XCTAssertNotNil(history.fallback(after: missing, at: missing.timestamp))
        history.observe(fix(2))
        XCTAssertEqual(history.anchor?.timestamp, start.addingTimeInterval(2))
    }
}

/// Distance-constrained scenarios, not an exact GPS replay: the exported logs
/// omit coordinates, bearings, some distances, and the selected train schedule.
final class November24LocationReplayTests: XCTestCase {
    func testLoggedDistanceScenarios() throws {
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let geometry = try JSONDecoder().decode(PATCOTrackGeometry.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_tracks.json")))
        let stations = try (2...14).reversed().map { code in
            try XCTUnwrap(feed.stops.first { $0.code == String(code) })
        }
        let base = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-24T22:31:42Z"))
        // Only observations whose timestamp, nearest station, distance and accuracy
        // appear together in the supplied export. Missing fixes are not invented.
        let rows: [(Double, String, Double, Double)] = [
            (0,"14",66,152), (20,"14",68,152), (37,"14",75,152),
            (67,"14",79,152), (86,"14",85,152), (102,"14",90,352),
            (153,"13",141,836), (191,"11",313,1414),
            (220,"11",69,1414), (249,"11",46,1414),
            (274,"11",126,1728), (291,"11",82,1760), (327,"10",290,1672)
        ]
        for bearing in [0.0, 90, 180, 270] {
            var progress = TripLocationProgress()
            // Explicit schedule assumption: minute-spaced Philadelphia stops.
            let schedule = Dictionary(uniqueKeysWithValues: stations.enumerated().map {
                ($0.element.id, base.addingTimeInterval(Double($0.offset) * 60))
            })
            print("REPLAY bearing=\(bearing); assumed minute-spaced schedule")
            for (seconds, code, distance, accuracy) in rows {
                let station = try XCTUnwrap(stations.first { $0.code == code })
                let angular = distance / 6_371_000
                let lat = station.latitude * .pi / 180
                let lon = station.longitude * .pi / 180
                let heading = bearing * .pi / 180
                let newLat = asin(sin(lat) * cos(angular) + cos(lat) * sin(angular) * cos(heading))
                let newLon = lon + atan2(sin(heading) * sin(angular) * cos(lat),
                                         cos(angular) - sin(lat) * sin(newLat))
                let time = base.addingTimeInterval(seconds)
                let reading = CLLocation(coordinate: .init(latitude: newLat * 180 / .pi,
                    longitude: newLon * 180 / .pi), altitude: 0, horizontalAccuracy: accuracy,
                    verticalAccuracy: -1, course: -1, speed: -1, timestamp: time)
                progress.observe(reading, stations: stations, geometry: geometry,
                    departure: base.addingTimeInterval(-57), arrival: base.addingTimeInterval(1800),
                    now: time, stationArrivals: schedule)
                let completed = stations.filter { progress.completedStationIds.contains($0.id) }.map(\.code)
                let nearby = progress.estimatedNearbyStation(stations: stations, now: time)?.code ?? "none"
                print("REPLAY +\(Int(seconds))s reported=\(code) completed=\(completed) current=\(nearby) \(progress.undergroundStatus ?? "")")
                XCTAssertTrue(progress.detectedStationIds.isEmpty, "Coarse fixes must never become precise detection")
                if seconds >= 274 {
                    XCTAssertNotEqual(nearby, "11", "Outward movement must suppress late presence at 8th")
                }
            }
        }
    }
}
