import CoreLocation
import XCTest
@testable import PATCOLogic

final class SafetyLocationEstimatorTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var stations: [Station] = []
    private var estimator: SafetyLocationEstimator!

    override func setUpWithError() throws {
        let folder = URL(fileURLWithPath: "NextPATCOTrain/Resources")
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf: folder.appendingPathComponent("patco_schedule.json")))
        stations = feed.stops
        let geometry = try JSONDecoder().decode(PATCOTrackGeometry.self, from: Data(contentsOf: folder.appendingPathComponent("patco_tracks.json")))
        estimator = SafetyLocationEstimator(stations: stations, geometry: geometry)
    }

    private func fix(_ second: Double, at point: CLLocationCoordinate2D? = nil, speed: Double = -1,
                     course: Double = -1, accuracy: Double = 5) -> CLLocation {
        CLLocation(coordinate: point ?? .init(latitude: 39.947648, longitude: -75.160003),
                   altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 1,
                   course: course, courseAccuracy: course < 0 ? -1 : 3,
                   speed: speed, speedAccuracy: speed < 0 ? -1 : 0.2,
                   timestamp: start.addingTimeInterval(second))
    }

    private func read(_ second: Double) -> SafetyLocationEstimator.Presentation? {
        estimator.presentation(at: start.addingTimeInterval(second))
    }

    private func observe(_ location: CLLocation) {
        estimator.observe(location, at: location.timestamp)
    }

    func testAllStopsWithAndWithoutMotionData() {
        for station in stations {
            estimator.reset()
            observe(fix(0, at: station.coordinate, speed: 0))
            XCTAssertEqual(read(0)?.detail, "At \(station.name) station")
            estimator.reset()
            for second in [0.0, 2, 4, 6, 8, 10] {
                observe(fix(second, at: station.coordinate))
                XCTAssertEqual(read(second)?.detail, second < 10 ? "\(station.name) station area" : "At \(station.name) station")
            }
        }
    }

    func testTrackLocationWithoutDirectionAndBothDirections() {
        observe(fix(0))
        XCTAssertEqual(read(0)?.detail, "Between 12/13th & Locust and 9/10th & Locust")
        observe(fix(1, speed: 12, course: 99))
        XCTAssertEqual(read(1)?.detail, "Heading Eastbound\nNext stop: 9/10th and Locust")
        estimator.reset()
        observe(fix(0, speed: 12, course: 279))
        XCTAssertEqual(read(0)?.detail, "Heading Westbound\nNext stop: 12/13th and Locust")
        XCTAssertEqual(read(60)?.detail, "Between 12/13th & Locust and 9/10th & Locust\nLast direction: Westbound")
    }

    func testMissingCourseRequiresProgressBeyondUncertainty() {
        for second in 0...9 {
            let offset = Double(second)
            let point = CLLocationCoordinate2D(latitude: 39.947648 - offset * 0.000017,
                                              longitude: -75.160003 + offset * 0.000138)
            observe(fix(offset, at: point, speed: 12))
            XCTAssertEqual(read(offset)?.detail.contains("Heading Eastbound"), second >= 2)
        }
        estimator.reset()
        for second in [0.0, 3, 6] {
            observe(fix(second, speed: 12))
            XCTAssertFalse(read(second)?.detail.contains("Heading") ?? true)
        }
    }

    func testApproachStopsClaimingNextStopBeforePossiblePassage() {
        observe(fix(0, speed: 24, course: 99))
        XCTAssertTrue(read(0)?.detail.contains("Next stop") == true)
        XCTAssertEqual(read(10)?.historical, true)
        XCTAssertFalse(read(10)?.detail.contains("Next stop") ?? true)
        XCTAssertTrue(read(10)?.detail.hasSuffix("Last direction: Eastbound") == true)
    }

    func testDropoutsNeverExtendLocationOrRepeatNextStopAsHistory() {
        observe(fix(0, speed: 12, course: 99))
        observe(fix(1, accuracy: 500))
        XCTAssertEqual(read(4)?.historical, false)
        for second in [6.0, 20, 100, 120] {
            observe(fix(second, accuracy: 500))
            XCTAssertEqual(read(second)?.observedAt, start)
            XCTAssertEqual(read(second)?.historical, true)
            XCTAssertTrue(read(second)?.detail.hasPrefix("Between ") == true)
        }
        XCTAssertNil(read(121))
    }

    func testNoFixAndInvalidReadingsCannotCreateEvidence() {
        observe(fix(0, accuracy: 51))
        observe(fix(1, accuracy: -1))
        estimator.observe(fix(3), at: start.addingTimeInterval(2))
        estimator.observe(fix(2), at: start.addingTimeInterval(18))
        XCTAssertNil(read(18))
        observe(fix(20))
        observe(fix(19, at: stations[0].coordinate, speed: 0))
        XCTAssertEqual(read(21)?.observedAt, start.addingTimeInterval(20))
        XCTAssertEqual(read(36)?.historical, true)
    }

    func testOffTrackDoesNotReportOldStationOrInventNextStop() {
        observe(fix(0, at: stations[0].coordinate, speed: 0))
        observe(fix(1, at: .init(latitude: 39.98, longitude: -75.16), speed: 12, course: 99))
        XCTAssertNil(read(1))
        observe(fix(2, at: .init(latitude: 39.98, longitude: -75.16), speed: 12, course: 99))
        XCTAssertNil(read(2))
        XCTAssertNil(read(18))
    }

    func testSingleStationJumpAndDuplicateCannotMoveTheRider() {
        observe(fix(0, at: stations[0].coordinate, speed: 0))
        observe(fix(1, at: stations[1].coordinate, speed: 0))
        observe(fix(1, at: stations[1].coordinate, speed: 0))
        XCTAssertNil(read(1))
        observe(fix(2, at: stations[0].coordinate, speed: 0))
        XCTAssertTrue(read(2)?.detail.contains(stations[0].name) == true)
        observe(fix(3, at: stations[0].coordinate, speed: 0))
        XCTAssertEqual(read(3)?.detail, "At \(stations[0].name) station")
    }

    func testTunnelBeforeOpeningAndStalledDelivery() {
        let env = LocationTestEnvironment()
        let provider = env.provider()
        provider.startUpdatingLocation()
        env.manager.send([fix(0, at: stations[0].coordinate, speed: 0)])
        for second in 1...60 {
            env.now = start.addingTimeInterval(Double(second))
            env.manager.send([fix(Double(second), accuracy: 600)])
        }
        provider.beginSafetyLocation(stations: stations)
        let historical = provider.safetyLocation?.presentation(at: env.now)
        XCTAssertEqual(historical?.observedAt, start)
        XCTAssertEqual(historical?.historical, true)
        provider.refreshSafetyLocationIfNeeded()
        XCTAssertEqual(env.manager.stops, 0)
        env.now += 16
        provider.refreshSafetyLocationIfNeeded()
        XCTAssertEqual(env.manager.stops, 1)
        XCTAssertTrue(env.manager.running)
    }

    func testBatchBeforeOpeningAndPermissionRevocation() throws {
        let env = LocationTestEnvironment()
        let provider = env.provider()
        let station = try XCTUnwrap(stations.first { $0.code == "10" })
        env.now = start.addingTimeInterval(10)
        let samples = [0.0, 2, 4, 6, 8, 10].map { fix($0, at: station.coordinate) }
        env.manager.send(samples.reversed())
        XCTAssertNil(provider.safetyLocation)
        provider.beginSafetyLocation(stations: stations)
        XCTAssertEqual(provider.safetyLocation?.presentation(at: env.now)?.detail, "At Franklin Square station")
        env.manager.authorize(.denied)
        XCTAssertNil(provider.safetyLocation?.presentation(at: env.now))
        env.manager.authorize(.authorizedAlways)
        provider.endSafetyLocation()
        provider.beginSafetyLocation(stations: stations)
        XCTAssertNil(provider.safetyLocation?.presentation(at: env.now))
    }
}
