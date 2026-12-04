import Foundation
import CoreLocation
import XCTest
@testable import PATCOLogic

final class BluetoothStationEvidenceTests: XCTestCase {
    func testBluetoothIsUnavailableInRelease14() {
        XCTAssertFalse(BluetoothReleaseAvailability.isEnabled)
    }
    private let now = Date(timeIntervalSince1970: 1_796_132_400)
    private let candidate = BluetoothStationEvidence.candidates[0]

    func testRepeatedSpacedReadingsProduceOnlyACandidate() throws {
        var evidence = BluetoothStationEvidence()
        for (index, seconds) in [0.0, 2, 4].enumerated() {
            let reading = try XCTUnwrap(evidence.observe(peripheralID: candidate.peripheralID,
                rssi: -80, at: now.addingTimeInterval(seconds), routeStations: [candidate.station]))
            XCTAssertEqual(reading.count, index + 1)
            XCTAssertEqual(reading.sustained, index == 2)
        }
        XCTAssertEqual(evidence.current(at: now.addingTimeInterval(14)).count, 1)
        XCTAssertTrue(evidence.current(at: now.addingTimeInterval(15)).isEmpty)
    }

    func testUnknownTravelingOffRouteAndInvalidSignalsAreIgnored() {
        var evidence = BluetoothStationEvidence()
        for id in ["4A9F0F62-3E05-A625-BF80-DA92CAF08DC6", "unknown", "Seos",
                   "00009800-0000-1000-8000-00177A000002"] {
            XCTAssertNil(evidence.observe(peripheralID: id, rssi: -40, at: now, routeStations: [candidate.station]))
        }
        XCTAssertNil(evidence.observe(peripheralID: candidate.peripheralID, rssi: -40, at: now, routeStations: ["Broadway"]))
        for rssi in [-120, -99, 0, 127] {
            XCTAssertNil(evidence.observe(peripheralID: candidate.peripheralID, rssi: rssi, at: now, routeStations: [candidate.station]))
        }
        XCTAssertTrue(evidence.current(at: now).isEmpty)
    }

    func testDuplicatesOutOfOrderAndLongGapsDoNotAccumulate() throws {
        var evidence = BluetoothStationEvidence()
        func read(_ seconds: Double) -> BluetoothStationEvidence.Reading? {
            evidence.observe(peripheralID: candidate.peripheralID, rssi: -70,
                at: now.addingTimeInterval(seconds), routeStations: [candidate.station])
        }
        XCTAssertNotNil(read(0))
        XCTAssertNil(read(0))
        XCTAssertNil(read(-1))
        XCTAssertNil(read(1))
        XCTAssertEqual(read(2)?.count, 2)
        let restarted = try XCTUnwrap(read(9))
        XCTAssertEqual(restarted.count, 1)
        XCTAssertFalse(restarted.sustained)
    }

    func testMultipleCandidatesRemainSeparate() {
        var evidence = BluetoothStationEvidence()
        let stations = Set(BluetoothStationEvidence.candidates.map(\.station))
        for candidate in BluetoothStationEvidence.candidates {
            for seconds in [0.0, 2, 4] {
                _ = evidence.observe(peripheralID: candidate.peripheralID, rssi: -80,
                    at: now.addingTimeInterval(seconds), routeStations: stations)
            }
        }
        XCTAssertEqual(evidence.current(at: now.addingTimeInterval(4)).filter(\.sustained).count, 3)
    }

    func testScanningAutomaticallyFollowsForegroundAndActiveTrip() {
        var session = JourneyProgressSession(key: "test", deepLink: "test", originName: "Ashland",
            destinationName: candidate.station, departure: now, arrival: now.addingTimeInterval(600), stops: [])
        XCTAssertTrue(BluetoothStationTestPolicy.canScan(foreground: true, session: session, now: now))
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: false, session: session, now: now))
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: true, session: nil, now: now))
        let camden = JourneyProgressSession(key: "camden", deepLink: "test", originName: "Broadway",
            destinationName: "City Hall", departure: now, arrival: now.addingTimeInterval(600), stops: [])
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: true, session: camden, now: now))
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: true, session: session,
            now: now.addingTimeInterval(86_400)))
        JourneyCoordinator.transition(&session, event: .arrive)
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: true, session: session, now: now))
    }

    func testMarksRequireSustainedUnambiguousSignalsAndStayWithTheirTrip() throws {
        var marks = BluetoothStationMarks(sessionKey: "first")
        let brief = BluetoothStationEvidence.Reading(candidate: candidate, firstSeen: now, lastSeen: now, count: 1, rssi: -80)
        let sustained = BluetoothStationEvidence.Reading(candidate: candidate, firstSeen: now,
            lastSeen: now.addingTimeInterval(4), count: 3, rssi: -80)
        marks.record(brief, sessionKey: "first", ambiguous: false)
        marks.record(sustained, sessionKey: "second", ambiguous: false)
        marks.record(sustained, sessionKey: "first", ambiguous: true)
        XCTAssertTrue(marks.stations.isEmpty)
        marks.record(sustained, sessionKey: "first", ambiguous: false)
        XCTAssertEqual(marks.stations(for: "first"), [candidate.station])
        XCTAssertTrue(marks.stations(for: "second").isEmpty)
        XCTAssertTrue(marks.stations(for: nil).isEmpty)
        let restored = try JSONDecoder().decode(BluetoothStationMarks.self, from: JSONEncoder().encode(marks))
        XCTAssertEqual(restored, marks)
    }

    func testBluetoothIsFallbackForMissingStaleOrInaccurateLocation() {
        let session = JourneyProgressSession(key: "test", deepLink: "test", originName: "Ashland",
            destinationName: candidate.station, departure: now, arrival: now.addingTimeInterval(600), stops: [])
        func fix(accuracy: Double = 5, age: Double = 0) -> CLLocation {
            CLLocation(coordinate: .init(latitude: 39.95, longitude: -75.15), altitude: 0,
                horizontalAccuracy: accuracy, verticalAccuracy: 1, timestamp: now.addingTimeInterval(-age))
        }
        func scans(_ location: CLLocation?, at date: Date? = nil) -> Bool {
            BluetoothStationTestPolicy.canScan(foreground: true, session: session, location: location, now: date ?? now)
        }
        XCTAssertTrue(scans(nil))
        XCTAssertFalse(scans(fix()))
        XCTAssertFalse(scans(fix(accuracy: 150, age: 30)))
        XCTAssertTrue(scans(fix(accuracy: 151)))
        XCTAssertTrue(scans(fix(accuracy: -1)))
        XCTAssertTrue(scans(fix(age: 31)))
        let lastFix = fix()
        XCTAssertFalse(scans(lastFix, at: now.addingTimeInterval(30)))
        XCTAssertTrue(scans(lastFix, at: now.addingTimeInterval(31)), "Fallback starts when callbacks cease")
        XCTAssertFalse(scans(fix(), at: now), "A fresh fix stops fallback again")
    }

    func testObserverHasNoArrivalOrRouteMutationAndStopsOnLifecycleChanges() throws {
        let source = try String(contentsOfFile: "NextPATCOTrain/BluetoothStationObserver.swift", encoding: .utf8)
        for forbidden in ["SharedRouteCoordinator", "TripTrackingController", "TripProgressStore", "confirmArrival", "connect("] {
            XCTAssertFalse(source.contains(forbidden), forbidden)
        }
        XCTAssertTrue(source.contains("central?.stopScan()"))
        XCTAssertTrue(source.contains("guard allowed else"))
        XCTAssertTrue(source.contains("self.session?.key != session?.key"))
        XCTAssertTrue(source.contains("ArrivalDiagnostics.record"))
        XCTAssertFalse(source.contains("bluetoothStationTestEnabled"))
        let view = try String(contentsOfFile: "NextPATCOTrain/DepartureDetailView.swift", encoding: .utf8)
        XCTAssertFalse(view.contains("Toggle(\"Bluetooth station test\""))
        let stops = try String(contentsOfFile: "NextPATCOTrain/TripStopTimeline.swift", encoding: .utf8)
        XCTAssertTrue(stops.contains("Text(\"Bluetooth detected\")"))
    }

    func testReplaySuppliedSurveys() throws {
        guard let path = ProcessInfo.processInfo.environment["PATCO_BLUETOOTH_SURVEY_DIR"] else {
            throw XCTSkip("Optional replay requires the user's local survey files")
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let files = try FileManager.default.contentsOfDirectory(atPath: path).filter { $0.hasSuffix(".jsonl") }
        let stations = Set(BluetoothStationEvidence.candidates.map(\.station))
        for day in ["1130", "1201"] {
            var samples: [(Date, String, Int)] = []
            for file in files.filter({ $0.contains(day) }) {
                let lines = try String(contentsOfFile: "\(path)/\(file)", encoding: .utf8).split(separator: "\n")
                for line in lines {
                    guard let event = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                          event["type"] as? String == "advertisement",
                          let fields = event["fields"] as? [String: String], let id = fields["peripheralID"],
                          let rssi = fields["rssiDBm"].flatMap(Int.init),
                          let timestamp = event["timestamp"] as? String, let date = formatter.date(from: timestamp) else { continue }
                    samples.append((date, id, rssi))
                }
            }
            var evidence = BluetoothStationEvidence()
            var matched = Set<String>()
            for (date, id, rssi) in samples.sorted(by: { $0.0 < $1.0 }) {
                if let reading = evidence.observe(peripheralID: id, rssi: rssi, at: date, routeStations: stations), reading.sustained {
                    matched.insert(reading.candidate.station)
                }
            }
            XCTAssertEqual(matched, stations, "Survey \(day)")
        }
    }
}
