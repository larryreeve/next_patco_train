#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import CoreLocation
import Foundation
import XCTest

final class UndergroundProgressGapTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func stations() throws -> [Station] {
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        return try (2...14).map { code in try XCTUnwrap(feed.stops.first { $0.code == String(code) }) }
    }

    private func record(_ progress: inout TripLocationProgress, stations: [Station], code: String,
                        time: Double, north: Double = 0, accuracy: Double = 1414,
                        speed: Double = -1, age: Double = 0) throws {
        let station = try XCTUnwrap(stations.first { $0.code == code })
        let reading = CLLocation(coordinate: .init(latitude: station.latitude + north / 111_195,
            longitude: station.longitude), altitude: 0, horizontalAccuracy: accuracy,
            verticalAccuracy: 1, course: -1, speed: speed, timestamp: base.addingTimeInterval(time))
        // Relative timing follows the Nov 24 excerpt. Coordinates are synthetic
        // offsets matching reported station distances, not a raw GPS replay.
        let scheduled = Dictionary(uniqueKeysWithValues: stations.map {
            ($0.id, base.addingTimeInterval(Double(Int($0.code)! - 7) * 120))
        })
        progress.observe(reading, stations: stations, geometry: PATCOTrackGeometry.bundled,
            departure: base.addingTimeInterval(-720), arrival: base.addingTimeInterval(1200),
            now: base.addingTimeInterval(time + age), stationArrivals: scheduled)
    }

    private func seeded(_ stations: [Station]) throws -> TripLocationProgress {
        var progress = TripLocationProgress()
        try record(&progress, stations: stations, code: "7", time: 0, accuracy: 5, speed: 0)
        return progress
    }

    private func roundTrip(_ progress: TripLocationProgress) throws -> TripLocationProgress {
        try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(progress))
    }

    func testCityHallRecognizedOnSecondReadingAcross47SecondGap() throws {
        let route = try stations()
        let city = try XCTUnwrap(route.first { $0.code == "9" })
        var progress = try seeded(route)
        // 8:43:34 received 11 seconds later, then 8:44:21. Previously the
        // 47-second gap discarded the first fix and required the 8:44:39 fix.
        try record(&progress, stations: route, code: "9", time: 330, north: 54, age: 11)
        XCTAssertFalse(progress.completedStationIds.contains(city.id))
        progress = try roundTrip(progress)
        try record(&progress, stations: route, code: "9", time: 377, north: 58)
        XCTAssertTrue(progress.completedStationIds.contains(city.id))
        XCTAssertFalse(progress.detectedStationIds.contains(city.id))
        XCTAssertEqual(progress.arrivalAnchorStationId, city.id)
        XCTAssertEqual(progress.arrivalAnchorAt, base.addingTimeInterval(377))
        XCTAssertNil(progress.observedDepartureTimes)
        progress = try roundTrip(progress)
        try record(&progress, stations: route, code: "9", time: 395, north: 400)
        XCTAssertTrue(progress.completedStationIds.contains(city.id), "Leaving the station must retain estimated passage")
        XCTAssertEqual(progress.arrivalAnchorAt, base.addingTimeInterval(377), "Departure drift must not refresh the ETA anchor")
    }

    func testExtendedGapRequiresConsistentIntermediateEvidence() throws {
        let route = try stations()
        let city = try XCTUnwrap(route.first { $0.code == "9" })
        for scenario in ["60 seconds", "expired", "movement", "conflict", "old anchor", "fast",
                         "inaccurate", "stale", "future", "duplicate", "out of order"] {
            var progress = try seeded(route)
            let first = scenario == "old anchor" ? 701.0 : 330
            try record(&progress, stations: route, code: "9", time: first, north: 20)
            if scenario == "conflict" {
                try record(&progress, stations: route, code: "8", time: first + 10)
            }
            let gap = scenario == "60 seconds" ? 60.0 : scenario == "expired" ? 60.1
                : scenario == "duplicate" ? 0 : scenario == "out of order" ? -1 : 47
            try record(&progress, stations: route, code: "9", time: first + gap,
                       north: scenario == "movement" ? 110 : 20,
                       accuracy: scenario == "inaccurate" ? 2500 : 1414,
                       speed: scenario == "fast" ? 10 : -1,
                       age: scenario == "stale" ? 16 : scenario == "future" ? -1 : 0)
            XCTAssertEqual(progress.completedStationIds.contains(city.id), scenario == "60 seconds", scenario)
            XCTAssertFalse(progress.detectedStationIds.contains(city.id), scenario)
            XCTAssertNil(progress.observedDepartureTimes, scenario)
            XCTAssertFalse(progress.completedStationIds.contains(route.last!.id), scenario)
        }
    }

    func testLongerGapDoesNotApplyToDestinationOrBootstrap() throws {
        let route = try stations()
        var destination = try seeded(route)
        try record(&destination, stations: route, code: "13", time: 720, accuracy: 5, speed: 0)
        try record(&destination, stations: route, code: "14", time: 840)
        XCTAssertTrue(destination.undergroundStatus?.contains("collecting distinct station readings") == true)
        try record(&destination, stations: route, code: "14", time: 887)
        XCTAssertFalse(destination.completedStationIds.contains(route.last!.id))

        var bootstrap = TripLocationProgress()
        for time in [330.0, 332, 379] {
            try record(&bootstrap, stations: route, code: "9", time: time)
        }
        XCTAssertTrue(bootstrap.completedStationIds.isEmpty, "Starting underground retains the existing stronger evidence requirements")
    }

    func testLaterStationEvidenceMarksEarlierStopAfterDeparture() throws {
        let route = try stations()
        let city = try XCTUnwrap(route.first { $0.code == "9" })
        let franklin = try XCTUnwrap(route.first { $0.code == "10" })
        var progress = try seeded(route)
        try record(&progress, stations: route, code: "9", time: 330, north: 54)
        let pending = progress
        _ = progress.undergroundProjection(stations: route, scheduled: [:], now: base.addingTimeInterval(400))
        XCTAssertEqual(progress, pending, "Time alone must not mark a stop passed")
        progress = try roundTrip(progress)
        try record(&progress, stations: route, code: "10", time: 450)
        XCTAssertTrue(progress.completedStationIds.contains(city.id), "Evidence at the next stop supports earlier passage")
        XCTAssertFalse(progress.completedStationIds.contains(franklin.id), "One fix does not confirm the current stop")
        progress = try roundTrip(progress)
        try record(&progress, stations: route, code: "11", time: 510)
        XCTAssertTrue(progress.completedStationIds.contains(franklin.id))
        XCTAssertFalse(progress.detectedStationIds.contains(city.id))
        XCTAssertFalse(progress.detectedStationIds.contains(franklin.id))
        XCTAssertNil(progress.observedDepartureTimes)
        XCTAssertFalse(progress.completedStationIds.contains(route.last!.id))
        XCTAssertEqual(progress.arrivalAnchorStationId, route.first { $0.code == "7" }?.id,
                       "After-departure passage must not invent an arrival-time anchor")
    }

    func testLegacyCandidateWithoutCoordinatesRetainsShorterGap() throws {
        let route = try stations()
        let city = try XCTUnwrap(route.first { $0.code == "9" })
        var progress = try seeded(route)
        try record(&progress, stations: route, code: "9", time: 330)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(progress)) as? [String: Any])
        legacy.removeValue(forKey: "urbanLatitude")
        legacy.removeValue(forKey: "urbanLongitude")
        progress = try JSONDecoder().decode(TripLocationProgress.self, from: JSONSerialization.data(withJSONObject: legacy))
        try record(&progress, stations: route, code: "9", time: 377)
        XCTAssertFalse(progress.completedStationIds.contains(city.id))
        try record(&progress, stations: route, code: "9", time: 383)
        XCTAssertTrue(progress.completedStationIds.contains(city.id))
    }
}
