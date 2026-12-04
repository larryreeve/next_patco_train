import CoreLocation
import Foundation
import XCTest
@testable import PATCOLogic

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
