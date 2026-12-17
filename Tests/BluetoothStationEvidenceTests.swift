import Foundation
import CoreLocation
import XCTest
@testable import PATCOLogic

final class BluetoothStationEvidenceTests: XCTestCase {
    func testEmptyFingerprintExportDoesNotCreateHistory() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let report = try UndergroundFingerprintLearner.exportSnapshot(now: now, defaults: defaults)
        XCTAssertEqual(report.fingerprintCount, 0)
        XCTAssertTrue(report.signals.isEmpty)
        XCTAssertNoThrow(try JSONEncoder().encode(report))
        XCTAssertNil(defaults.data(forKey: "undergroundFingerprintVotes.v1"))
    }

    func testUndergroundLearningRequiresIndependentDaysAndExpires() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var learner = UndergroundFingerprintLearner(defaults: defaults)
        let baseline = BluetoothStationEvidence.candidates
        let route = BluetoothStationEvidence.undergroundStations
        let known = try XCTUnwrap(Data(base64Encoded: baseline[0].manufacturerDataBase64))
        var novel = known
        novel[18] ^= 1
        func visit(_ day: Int, trip: String, anchor: Int? = 0, strength: Int = -65,
                   stops: Set<String>? = nil, direction: UndergroundFingerprintLearner.Direction = .eastbound) -> String? {
            learner.resetScan()
            let start = now.addingTimeInterval(Double(day) * 86400)
            if let anchor {
                let item = baseline[anchor]
                XCTAssertNil(learner.observe(payload: Data(base64Encoded: item.manufacturerDataBase64)!,
                    radio: item.peripheralID, rssi: -60, at: start, trip: trip, direction: direction, route: route,
                    location: nil, stations: []))
            }
            var station: String?
            for t in [0.0, 3, 6] {
                station = learner.observe(payload: novel, radio: "radio\(day)", rssi: strength,
                    at: start.addingTimeInterval(t), trip: trip, direction: direction, route: stops ?? route,
                    location: nil, stations: [])?.candidate.station
                if t < 6 { XCTAssertNil(station) }
            }
            return station
        }
        for i in 0..<6 { XCTAssertNil(visit(0, trip: "same-day\(i)")) }
        XCTAssertNil(visit(1, trip: "same-day0"))
        XCTAssertNil(visit(2, trip: "probe", anchor: nil))
        XCTAssertTrue(learner.event?.contains("1/2 prior trips") == true)
        XCTAssertEqual(visit(3, trip: "second"), baseline[0].station)
        XCTAssertEqual(learner.matchMethod, .provisionalFingerprint)
        let saved = try XCTUnwrap(defaults.data(forKey: "undergroundFingerprintVotes.v1"))
        let report = try UndergroundFingerprintLearner.exportSnapshot(now: now.addingTimeInterval(4 * 86400), defaults: defaults)
        XCTAssertEqual(report.fingerprintCount, 1)
        let signal = try XCTUnwrap(report.signals.first)
        XCTAssertEqual(signal.station, baseline[0].station)
        XCTAssertEqual(signal.direction, "eastbound")
        XCTAssertEqual(signal.qualifyingTrips, 2)
        XCTAssertEqual(signal.status, "Trusted for future trips")
        let json = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        XCTAssertFalse(json.contains("same-day0"))
        XCTAssertFalse(json.contains(baseline[0].peripheralID))
        XCTAssertFalse(json.contains(novel.base64EncodedString()))
        XCTAssertEqual(defaults.data(forKey: "undergroundFingerprintVotes.v1"), saved)
        learner = UndergroundFingerprintLearner(defaults: defaults)
        XCTAssertNil(visit(3, trip: "second", anchor: nil))
        XCTAssertEqual(visit(4, trip: "third", anchor: nil), baseline[0].station)
        XCTAssertEqual(learner.matchMethod, .learnedFingerprint)
        XCTAssertNil(visit(7, trip: "weak", anchor: nil, strength: -95))
        XCTAssertNil(visit(7, trip: "opposite", anchor: nil, direction: .westbound))
        XCTAssertNil(visit(7, trip: "off", anchor: nil, stops: ["Ashland"]))
        XCTAssertEqual(visit(7, trip: "new", anchor: nil), baseline[0].station)
        XCTAssertNil(visit(8, trip: "conflict", anchor: 1, direction: .westbound))
        learner = UndergroundFingerprintLearner(defaults: defaults)
        XCTAssertNil(visit(9, trip: "blocked", anchor: nil))
        XCTAssertNil(visit(40, trip: "day40"))
        XCTAssertEqual(visit(41, trip: "day41"), baseline[0].station)
        XCTAssertEqual(learner.matchMethod, .provisionalFingerprint)
        XCTAssertEqual(visit(45, trip: "again", anchor: nil), baseline[0].station)
        XCTAssertNil(visit(76, trip: "expired", anchor: nil))
    }

    func testLearningOnlyWithPreciseUndergroundFixes() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var learner = UndergroundFingerprintLearner(defaults: defaults)
        var payload = try XCTUnwrap(Data(base64Encoded: BluetoothStationEvidence.candidates[0].manufacturerDataBase64))
        payload[18] ^= 2
        func train(_ name: String, accuracy: Double, age: Double = 0) -> String? {
            learner.resetScan()
            let station = Station(id: "10", code: "10", name: name,
                latitude: 39.955, longitude: -75.151, zone: "6", url: "")
            for t in [0.0, 3, 6] {
                let date = now.addingTimeInterval(t)
                let fix = CLLocation(coordinate: station.location.coordinate, altitude: 0,
                    horizontalAccuracy: accuracy, verticalAccuracy: 5, timestamp: date.addingTimeInterval(-age))
                XCTAssertNil(learner.observe(payload: payload, radio: "new", rssi: -60,
                    at: date, trip: "trip", direction: .eastbound, route: [name], location: fix, stations: [station]))
            }
            return learner.event
        }
        XCTAssertNil(train("Ashland", accuracy: 5))
        XCTAssertTrue(train("Franklin Square", accuracy: 45)?.contains("no eligible station anchor") == true)
        XCTAssertTrue(train("Franklin Square", accuracy: 5, age: 10)?.contains("no eligible station anchor") == true)
        XCTAssertTrue(train("Franklin Square", accuracy: 5)?.contains("corroborated days: 1") == true)
    }

    func testWeakCorridorObservationsStayDiagnosticOnly() throws {
        let route = ["9/10th and Locust", "8th and Market", "Franklin Square"]
        XCTAssertEqual(UndergroundFingerprintLearner.direction(for: route), .eastbound)
        XCTAssertEqual(UndergroundFingerprintLearner.direction(for: route.reversed()), .westbound)
        XCTAssertNil(UndergroundFingerprintLearner.direction(for: ["Ashland", "Woodcrest"]))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var learner = UndergroundFingerprintLearner(defaults: defaults)
        var data = try XCTUnwrap(Data(base64Encoded: BluetoothStationEvidence.candidates[0].manufacturerDataBase64))
        data[18] ^= 1
        for day in 0...6 {
            let start = now.addingTimeInterval(Double(day) * 86400)
            let trip = "ride\(day)"
            func sample(_ seconds: Double, _ strength: Int) {
                XCTAssertNil(learner.observe(payload: data, radio: "candidate", rssi: strength,
                    at: start.addingTimeInterval(seconds), trip: trip, direction: .eastbound,
                    route: Set(route), location: nil, stations: []))
            }
            XCTAssertNil(learner.mark(route[0], at: start, route: route, trip: trip))
            for t in [60.0, 63, 66] { sample(t, -92) }
            XCTAssertTrue(learner.event?.contains("no vote") == true)
            let report = learner.mark(route[2], at: start.addingTimeInterval(180), route: route, trip: trip)
            XCTAssertTrue(report?.contains("8th and Market") == true)
            for t in [190.0, 193, 196] { sample(t, -60) }
        }
        XCTAssertNil(defaults.data(forKey: "undergroundFingerprintVotes.v1"))
    }

    func testFranklinPassageRequiresBothAdjacentMarksInOrder() {
        let route = ["8th and Market", "Franklin Square", "City Hall"]
        let end = now.addingTimeInterval(375)
        var marks = [route[0]: now, route[2]: end]
        func inferred(_ names: [String]) -> Set<String> {
            BluetoothStationTestPolicy.bracketedStops(route: names, sightings: marks, departure: now, now: end)
        }
        XCTAssertEqual(inferred(route), ["Franklin Square"])
        XCTAssertTrue(inferred(Array(route.reversed())).isEmpty)
        XCTAssertTrue(inferred([route[0], route[2]]).isEmpty)
        marks[route[1]] = now.addingTimeInterval(120)
        XCTAssertTrue(inferred(route).isEmpty)
        marks = [route[0]: now]
        XCTAssertTrue(inferred(route).isEmpty)
    }

    func testCoverageCountsDistinctTripsWithoutRegisteringUnknownSignals() {
        let payload = Data([1, 2, 3])
        func trip(_ key: String, reverse: Bool) -> [SharedWidgetDiagnostics.Event] {
            let names = reverse ? ["City Hall", "", "8th and Market"] : ["8th and Market", "", "City Hall"]
            return names.enumerated().map { index, name in
                let date = now.addingTimeInterval(Double(index * 150))
                var context = DiagnosticContext(component: "app.bluetooth.station-test", journeyID: key,
                                                observationTimestamp: date, decision: .observed)
                var evidence = BluetoothDiagnosticEvidence(monitoringID: key, foreground: true,
                    authorization: "allowedAlways", radioState: "poweredOn", scanning: true,
                    locationUsable: false, station: name, callbackCount: 1, outcomeCounts: [:])
                if name.isEmpty {
                    evidence.candidate = .init(peripheralID: key, advertisedName: nil, services: [],
                        manufacturerDataBase64: payload.base64EncodedString(), firstSeen: date, lastSeen: date,
                        count: 1, rssiDBm: -85, strongestRSSI: -85)
                }
                context.bluetooth = evidence
                return .init(id: UUID(), date: date, title: name.isEmpty ? "Bluetooth candidate observed" : "Station marked by Bluetooth",
                             detail: "", context: context)
            }
        }
        let first = trip("1", reverse: false)
        let reports = FranklinCoverage.reports(first + first + trip("2", reverse: false) + trip("3", reverse: true))
        XCTAssertEqual(reports.count, 2)
        XCTAssertTrue(reports.first?.detail.contains("2 trip(s), opposite direction: 1") == true)
        var evidence = BluetoothStationEvidence()
        XCTAssertNil(evidence.observe(peripheralID: "1", rssi: -85, at: now,
                                      routeStations: ["Franklin Square"], manufacturerData: payload))
    }

    func testBluetoothIsAvailableInRelease15() {
        XCTAssertTrue(BluetoothReleaseAvailability.isEnabled)
    }

    func testPermissionIsRequestedOnlyFromExplicitTrackingControl() throws {
        let observer = try String(contentsOfFile: "NextPATCOTrain/BluetoothStationObserver.swift", encoding: .utf8)
        XCTAssertTrue(observer.contains("CBCentralManager.authorization == .notDetermined"))
        XCTAssertTrue(observer.contains("guard CBCentralManager.authorization == .allowedAlways else"))
        let view = try String(contentsOfFile: "NextPATCOTrain/DepartureDetailView.swift", encoding: .utf8)
        XCTAssertTrue(view.contains("bluetoothStationTest.requestPermissionForTracking()"))
        let survey = try String(contentsOfFile: "NextPATCOTrain/BluetoothSurveyView.swift", encoding: .utf8)
        XCTAssertTrue(survey.contains("guard CBCentralManager.authorization == .allowedAlways else"))
        let plist = try String(contentsOfFile: "NextPATCOTrain/Info.plist", encoding: .utf8)
        XCTAssertTrue(plist.contains("NSBluetoothAlwaysUsageDescription"))
        XCTAssertTrue(plist.contains("Bluetooth helps detect station arrivals"))
    }
    private let now = Date(timeIntervalSince1970: 1_796_132_400)
    private let candidate = BluetoothStationEvidence.candidates[0]

    func testExactManufacturerMatchWorksWithDifferentPhoneIdentifiers() throws {
        for candidate in BluetoothStationEvidence.candidates {
            var evidence = BluetoothStationEvidence()
            let payload = try XCTUnwrap(Data(base64Encoded: candidate.manufacturerDataBase64))
            for second in [0.0, 2, 4] {
                let reading = try XCTUnwrap(evidence.observe(peripheralID: "another-phone-id", rssi: -80,
                    at: now.addingTimeInterval(second), routeStations: [candidate.station],
                    manufacturerData: second == 0 ? payload : nil))
                XCTAssertEqual(reading.candidate, candidate)
                var marks = BluetoothStationMarks(sessionKey: "trip")
                marks.record(reading, sessionKey: "trip")
                XCTAssertEqual(marks.stations(for: "trip"), [candidate.station])
            }
            evidence = BluetoothStationEvidence()
            XCTAssertNil(evidence.observe(peripheralID: "another-phone-id", rssi: -80,
                at: now.addingTimeInterval(10), routeStations: [candidate.station]),
                "Restarting scanning discards learned identifiers")
        }
    }

    func testPartialConflictingAndOffRouteFingerprintsCannotMarkStations() throws {
        var evidence = BluetoothStationEvidence()
        let payload = try XCTUnwrap(Data(base64Encoded: candidate.manufacturerDataBase64))
        var changed = payload
        changed[changed.count - 1] ^= 1
        for data in [Data(payload.prefix(9)), changed, Data("Seos".utf8), Data()] {
            XCTAssertNil(evidence.observe(peripheralID: "unknown", rssi: -80, at: now,
                routeStations: [candidate.station], manufacturerData: data))
        }
        XCTAssertNil(evidence.observe(peripheralID: "unknown", rssi: -80, at: now,
            routeStations: ["Broadway"], manufacturerData: payload))
        XCTAssertNil(evidence.observe(peripheralID: "unknown", rssi: -80, at: now,
            routeStations: [candidate.station]), "Off-route matches must not establish an alias")
        let conflicting = Data(base64Encoded: BluetoothStationEvidence.candidates[1].manufacturerDataBase64)!
        XCTAssertNil(evidence.observe(peripheralID: candidate.peripheralID, rssi: -80, at: now,
            routeStations: Set(BluetoothStationEvidence.candidates.map(\.station)), manufacturerData: conflicting))
        XCTAssertTrue(evidence.current(at: now).isEmpty)
    }

    func testDifferentRadiosKeepIndependentDiagnosticCounts() throws {
        var evidence = BluetoothStationEvidence()
        let payload = try XCTUnwrap(Data(base64Encoded: candidate.manufacturerDataBase64))
        for second in [0.0, 2, 4] {
            let reading = try XCTUnwrap(evidence.observe(peripheralID: "radio-\(second)", rssi: -80,
                at: now.addingTimeInterval(second), routeStations: [candidate.station], manufacturerData: payload))
            XCTAssertEqual(reading.count, 1)
        }
    }

    func testFirstReadingMarksStationWithoutWaitingForRepeatedReadings() throws {
        var evidence = BluetoothStationEvidence()
        var marks = BluetoothStationMarks(sessionKey: "trip")
        for (index, seconds) in [0.0, 2, 4].enumerated() {
            let reading = try XCTUnwrap(evidence.observe(peripheralID: candidate.peripheralID,
                rssi: -80, at: now.addingTimeInterval(seconds), routeStations: [candidate.station]))
            XCTAssertEqual(reading.count, index + 1)
            marks.record(reading, sessionKey: "trip")
            XCTAssertEqual(marks.stations[candidate.station], now, "First detection time must not move")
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
        for rssi in [-128, 127, 128] {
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
        XCTAssertEqual(evidence.current(at: now.addingTimeInterval(4)).count, BluetoothStationEvidence.candidates.count)
    }

    func testScanningContinuesInBackgroundOnlyForActiveTrips() {
        var session = JourneyProgressSession(key: "test", deepLink: "test", originName: "Ashland",
            destinationName: candidate.station, departure: now, arrival: now.addingTimeInterval(600), stops: [])
        XCTAssertTrue(BluetoothStationTestPolicy.canScan(foreground: true, session: session, now: now))
        XCTAssertTrue(BluetoothStationTestPolicy.canScan(foreground: false, session: session, now: now))
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: false, session: nil, now: now))
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: true, session: nil, now: now))
        let camden = JourneyProgressSession(key: "camden", deepLink: "test", originName: "Broadway",
            destinationName: "City Hall", departure: now, arrival: now.addingTimeInterval(600), stops: [])
        XCTAssertTrue(BluetoothStationTestPolicy.canScan(foreground: true, session: camden, now: now))
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: true, session: session,
            now: now.addingTimeInterval(86_400)))
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: false, session: session,
            now: now.addingTimeInterval(86_400)))
        JourneyCoordinator.transition(&session, event: .arrive)
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: true, session: session, now: now))
        XCTAssertFalse(BluetoothStationTestPolicy.canScan(foreground: false, session: session, now: now))
    }

    func testSingleReadingMarksStayWithTheirTrip() throws {
        var marks = BluetoothStationMarks(sessionKey: "first")
        let brief = BluetoothStationEvidence.Reading(candidate: candidate, firstSeen: now, lastSeen: now, count: 1, rssi: -80)
        marks.record(brief, sessionKey: "second")
        XCTAssertTrue(marks.stations.isEmpty)
        marks.record(brief, sessionKey: "first")
        XCTAssertEqual(marks.stations(for: "first"), [candidate.station])
        XCTAssertTrue(marks.stations(for: "second").isEmpty)
        XCTAssertTrue(marks.stations(for: nil).isEmpty)
        let restored = try JSONDecoder().decode(BluetoothStationMarks.self, from: JSONEncoder().encode(marks))
        XCTAssertEqual(restored, marks)
    }

    func testWeakSingleSignalsAndAdjacentStationSignalsAreNotSuppressed() throws {
        var evidence = BluetoothStationEvidence()
        var marks = BluetoothStationMarks(sessionKey: "trip")
        let candidates = Array(BluetoothStationEvidence.candidates.prefix(2))
        let route = candidates.map(\.station)
        for candidate in candidates {
            let reading = try XCTUnwrap(evidence.observe(peripheralID: candidate.peripheralID,
                rssi: -120, at: now, routeStations: Set(route)))
            marks.record(reading, sessionKey: "trip", orderedStations: route)
        }
        XCTAssertEqual(marks.stations(for: "trip"), Set(route))
    }

    func testBluetoothIsFallbackForMissingStaleOrInaccurateLocation() {
        let session = JourneyProgressSession(key: "test", deepLink: "test", originName: "Ashland",
            destinationName: candidate.station, departure: now, arrival: now.addingTimeInterval(600), stops: [])
        func fix(accuracy: Double = 5, age: Double = 0) -> CLLocation {
            CLLocation(coordinate: .init(latitude: 39.95, longitude: -75.15), altitude: 0,
                horizontalAccuracy: accuracy, verticalAccuracy: 1, timestamp: now.addingTimeInterval(-age))
        }
        func scans(_ location: CLLocation?, at date: Date? = nil) -> Bool {
            BluetoothStationTestPolicy.canScan(foreground: false, session: session, location: location, now: date ?? now)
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

    func testUsableGPSOverlapsBluetoothOnlyNearAnUndergroundStopOnTheActiveRoute() {
        let franklin = Station(id: "10", code: "10", name: "Franklin Square",
            latitude: 39.955, longitude: -75.151, zone: "6", url: "")
        let session = JourneyProgressSession(key: "test", deepLink: "test", originName: "Ashland",
            destinationName: franklin.name, departure: now, arrival: now.addingTimeInterval(600), stops: [])
        func scans(latitude: Double, at time: Date = Date(timeIntervalSince1970: 1_796_132_400)) -> Bool {
            let fix = CLLocation(coordinate: .init(latitude: latitude, longitude: franklin.longitude),
                altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 1, timestamp: time)
            return BluetoothStationTestPolicy.canScan(foreground: false, session: session,
                location: fix, stations: [franklin], now: time)
        }
        XCTAssertTrue(scans(latitude: franklin.latitude, at: now))
        XCTAssertFalse(scans(latitude: franklin.latitude + 0.01, at: now))
        XCTAssertFalse(scans(latitude: franklin.latitude, at: now.addingTimeInterval(-1)))
    }

    func testEveryUndergroundStationHasExplicitCoverage() {
        XCTAssertEqual(BluetoothStationEvidence.undergroundStations.count, 7)
        XCTAssertTrue(BluetoothStationEvidence.unsupportedStations.isEmpty)
        XCTAssertEqual(Set(BluetoothStationEvidence.candidates.map(\.station)),
            ["Broadway", "City Hall", "Franklin Square", "8th and Market", "9/10th and Locust", "12/13th and Locust", "15/16th and Locust"])
    }

    func testBroadwaySurveyFingerprintMatchesOnRoute() throws {
        var evidence = BluetoothStationEvidence()
        let payload = try XCTUnwrap(Data(base64Encoded: "LgEVSdO2ALYqRkwwTjdKMExIUw=="))
        let reading = evidence.observe(peripheralID: UUID().uuidString, rssi: -90, at: Date(),
            routeStations: ["Broadway", "City Hall"], manufacturerData: payload)
        XCTAssertEqual(reading?.candidate.station, "Broadway")
    }

    func testLaterStationNeverBackfillsMissingStopsInEitherDirection() throws {
        let original = ["Broadway", "City Hall", "Franklin Square", "8th and Market", "9/10th and Locust", "12/13th and Locust", "15/16th and Locust"]
        for route in [original, Array(original.reversed())] {
            var marks = BluetoothStationMarks(sessionKey: "trip")
            let candidates = BluetoothStationEvidence.candidates.sorted {
                route.firstIndex(of: $0.station)! < route.firstIndex(of: $1.station)!
            }
            for (index, candidate) in candidates.enumerated() {
                let date = now.addingTimeInterval(Double(index * 60))
                let reading = BluetoothStationEvidence.Reading(candidate: candidate, firstSeen: date,
                    lastSeen: date, count: 1, rssi: -80)
                marks.record(reading, sessionKey: "trip", orderedStations: route)
                XCTAssertEqual(Set(marks.stations.keys), Set(candidates.prefix(index + 1).map(\.station)))
                XCTAssertTrue(Set(marks.stations.keys).isDisjoint(with: BluetoothStationEvidence.unsupportedStations))
            }
            let saved = marks
            let backward = BluetoothStationEvidence.Reading(candidate: candidates[0], firstSeen: now.addingTimeInterval(500),
                lastSeen: now.addingTimeInterval(504), count: 3, rssi: -70)
            marks.record(backward, sessionKey: "trip", orderedStations: route)
            XCTAssertEqual(marks, saved, "Old station signals cannot move progress backward")
            XCTAssertEqual(try JSONDecoder().decode(BluetoothStationMarks.self, from: JSONEncoder().encode(marks)), marks)
        }
    }

    func testLegacyInferredDeparturesAreDiscardedOnRestore() throws {
        let data = Data(#"{"sessionKey":"trip","stations":{"8th and Market":42},"departureInferredBy":{"Broadway":42,"City Hall":42}}"#.utf8)
        let marks = try JSONDecoder().decode(BluetoothStationMarks.self, from: data)
        XCTAssertEqual(marks.stations(for: "trip"), ["8th and Market"])
        let restored = String(decoding: try JSONEncoder().encode(marks), as: UTF8.self)
        XCTAssertFalse(restored.contains("departureInferredBy"))
        XCTAssertFalse(restored.contains("Broadway"))
        XCTAssertFalse(restored.contains("City Hall"))
    }

    func testSignalDisappearanceDoesNotCreateDeparture() throws {
        var evidence = BluetoothStationEvidence()
        var marks = BluetoothStationMarks(sessionKey: "trip")
        for second in [0.0, 2, 4] {
            let reading = try XCTUnwrap(evidence.observe(peripheralID: candidate.peripheralID, rssi: -80,
                at: now.addingTimeInterval(second), routeStations: [candidate.station]))
            marks.record(reading, sessionKey: "trip", orderedStations: [candidate.station])
        }
        let saved = marks
        XCTAssertTrue(evidence.current(at: now.addingTimeInterval(60)).isEmpty)
        XCTAssertEqual(marks, saved)
        evidence = BluetoothStationEvidence()
        XCTAssertTrue(evidence.current(at: now.addingTimeInterval(120)).isEmpty)
        XCTAssertEqual(marks, saved, "Scan interruption is not a departure")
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
        XCTAssertTrue(source.contains("CBAdvertisementDataManufacturerDataKey"))
        XCTAssertFalse(source.contains("Station departure inferred"))
        XCTAssertFalse(source.contains("filter(\\.sustained)"))
        XCTAssertFalse(source.contains("Bluetooth paused while app is closed"))
        let plist = try Data(contentsOf: URL(fileURLWithPath: "NextPATCOTrain/Info.plist"))
        let properties = try XCTUnwrap(PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
        XCTAssertTrue((properties["UIBackgroundModes"] as? [String] ?? []).contains("bluetooth-central"))
        let content = try String(contentsOfFile: "NextPATCOTrain/ContentView.swift", encoding: .utf8)
        XCTAssertTrue(content.contains("model.locationProvider.onLocationUnavailable ="))
        XCTAssertFalse(source.contains("bluetoothStationTestEnabled"))
        let view = try String(contentsOfFile: "NextPATCOTrain/DepartureDetailView.swift", encoding: .utf8)
        XCTAssertFalse(view.contains("Toggle(\"Bluetooth station test\""))
        let stops = try String(contentsOfFile: "NextPATCOTrain/TripStopTimeline.swift", encoding: .utf8)
        XCTAssertFalse(stops.contains("Text(\"Bluetooth detected\")"))
        XCTAssertTrue(stops.contains("if isBluetoothDetected {\n                        Image(systemName: \"checkmark.circle.fill\")"))
        XCTAssertTrue(stops.contains(".foregroundStyle(.teal)"))
        XCTAssertTrue(stops.contains("else if isInferredPassed {\n                        Circle()"))
        XCTAssertFalse(stops.contains("Text(\"Passed (inferred)"))
    }

    func testReplaySuppliedSurveys() throws {
        guard let path = ProcessInfo.processInfo.environment["PATCO_BLUETOOTH_SURVEY_DIR"] else {
            throw XCTSkip("Optional replay requires the user's local survey files")
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let files = try FileManager.default.contentsOfDirectory(atPath: path).filter {
            $0.hasPrefix("bluetooth-survey-") && $0.hasSuffix(".jsonl")
        }
        let stations = Set(BluetoothStationEvidence.candidates.map(\.station))
        let expectedByDay: [String: Set<String>] = [
            "1130": stations,
            "1201": stations,
            "1202": ["City Hall", "8th and Market", "9/10th and Locust", "12/13th and Locust", "15/16th and Locust"],
            "1207": stations
        ]
        let fingerprintExpectedByDay: [String: Set<String>] = [
            "1130": ["City Hall", "Franklin Square", "8th and Market", "9/10th and Locust", "15/16th and Locust"],
            "1201": ["Franklin Square", "8th and Market", "9/10th and Locust", "12/13th and Locust", "15/16th and Locust"],
            "1202": ["8th and Market", "9/10th and Locust", "15/16th and Locust"],
            "1207": ["City Hall", "Franklin Square", "8th and Market", "9/10th and Locust", "12/13th and Locust", "15/16th and Locust"]
        ]
        for (day, count) in [("1130", 3), ("1201", 4), ("1202", 2), ("1207", 4)] {
            XCTAssertEqual(files.filter { $0.contains(day) }.count, count, "Replay requires all supplied survey files")
            var samples: [(Date, String, Int, Data?)] = []
            for file in files.filter({ $0.contains(day) }) {
                let lines = try String(contentsOfFile: "\(path)/\(file)", encoding: .utf8).split(separator: "\n")
                for line in lines {
                    guard let event = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                          event["type"] as? String == "advertisement",
                          let fields = event["fields"] as? [String: String], let id = fields["peripheralID"],
                          let rssi = fields["rssiDBm"].flatMap(Int.init),
                          let timestamp = event["timestamp"] as? String, let date = formatter.date(from: timestamp) else { continue }
                    samples.append((date, id, rssi, fields["manufacturerDataBase64"].flatMap { Data(base64Encoded: $0) }))
                }
            }
            var evidence = BluetoothStationEvidence()
            var fingerprintEvidence = BluetoothStationEvidence()
            var matched = Set<String>()
            var fingerprintMatched = Set<String>()
            for (date, id, rssi, payload) in samples.sorted(by: { $0.0 < $1.0 }) {
                if let reading = evidence.observe(peripheralID: id, rssi: rssi, at: date, routeStations: stations,
                    manufacturerData: payload) {
                    matched.insert(reading.candidate.station)
                }
                if let reading = fingerprintEvidence.observe(peripheralID: "different-phone-\(id)", rssi: rssi,
                    at: date, routeStations: stations, manufacturerData: payload) {
                    fingerprintMatched.insert(reading.candidate.station)
                }
            }
            XCTAssertEqual(matched, expectedByDay[day], "Survey \(day)")
            // Even a single identifying payload now counts as a station detection.
            XCTAssertEqual(fingerprintMatched, fingerprintExpectedByDay[day], "Fingerprint-only survey \(day)")
            XCTAssertTrue(matched.isDisjoint(with: BluetoothStationEvidence.unsupportedStations))
            print("Bluetooth replay \(day): \(matched.sorted().joined(separator: ", "))")
            print("Bluetooth fingerprint-only replay \(day): \(fingerprintMatched.sorted().joined(separator: ", "))")
        }
    }
}
