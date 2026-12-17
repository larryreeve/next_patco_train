import Foundation
import XCTest
@testable import PATCOLogic

final class BluetoothDiagnosticsTests: XCTestCase {
    func testCandidateCollectionIsBoundedFilteredAndThrottled() throws {
        var collector = BluetoothCandidateCollector()
        let date = Date(timeIntervalSince1970: 1000)
        for name in ["AirPods", "JBL Flip", "Keyboard", "Mouse", "iPhone"] {
            XCTAssertNil(collector.observe(id: name, name: name, services: [], manufacturerData: nil, rssi: -50, at: date))
        }
        XCTAssertNil(collector.observe(id: "invalid", name: nil, services: [], manufacturerData: nil, rssi: 127, at: date))
        let first = try XCTUnwrap(collector.observe(id: "radio", name: "Radio", services: ["9800"], manufacturerData: Data([1, 2]), rssi: -70, at: date))
        XCTAssertEqual(first.manufacturerDataBase64, "AQI=")
        XCTAssertEqual(first.count, 1)
        XCTAssertNil(collector.observe(id: "radio", name: "Radio", services: ["9800"], manufacturerData: Data([1, 2]), rssi: -40, at: date.addingTimeInterval(1)))
        let next = try XCTUnwrap(collector.observe(id: "radio", name: "Radio", services: ["9800"], manufacturerData: Data([1, 2]), rssi: -60, at: date.addingTimeInterval(30)))
        XCTAssertEqual(next.count, 3)
        XCTAssertEqual(next.strongestRSSI, -40)
        XCTAssertEqual(next.firstSeen, date)
        XCTAssertEqual(try JSONDecoder().decode(BluetoothCandidateSnapshot.self, from: JSONEncoder().encode(next)), next)
        for index in 0..<255 {
            XCTAssertNotNil(collector.observe(id: "r\(index)", name: nil, services: [], manufacturerData: nil, rssi: -60, at: date))
        }
        XCTAssertNil(collector.observe(id: "overflow", name: nil, services: [], manufacturerData: nil, rssi: -60, at: date))
        let event = SharedWidgetDiagnostics.Event(id: UUID(), date: date, title: "Bluetooth candidate observed", detail: "Unverified", context: nil)
        XCTAssertTrue(ArrivalLogRetention.isBluetoothSample(event))
    }

    private let now = Date(timeIntervalSince1970: 1_797_000_000)
    private let candidate = BluetoothStationEvidence.candidates[0]

    func testReasonsAndMatchMethodsExplainEveryObservationPath() throws {
        var evidence = BluetoothStationEvidence()
        let route = Set(BluetoothStationEvidence.candidates.map(\.station))
        func read(_ id: String, _ second: Double = 0, rssi: Int = -80,
                  stations: Set<String>? = nil, payload: Data? = nil) -> BluetoothStationEvidence.Reading? {
            evidence.observe(peripheralID: id, rssi: rssi, at: now.addingTimeInterval(second),
                routeStations: stations ?? route, manufacturerData: payload)
        }
        XCTAssertNil(read("unknown"))
        XCTAssertEqual(evidence.lastDecision, .unknownDevice)
        XCTAssertNil(read(candidate.peripheralID, rssi: 127))
        XCTAssertEqual(evidence.lastDecision, .invalidRSSI)
        XCTAssertNil(evidence.lastMatchMethod)
        XCTAssertNil(read(candidate.peripheralID, stations: ["Broadway"]))
        XCTAssertEqual(evidence.lastDecision, .offRoute)
        XCTAssertEqual(evidence.lastMatchedStation, candidate.station)
        XCTAssertNotNil(read(candidate.peripheralID))
        XCTAssertEqual(evidence.lastDecision, .matched)
        XCTAssertEqual(evidence.lastMatchMethod, .peripheralID)
        XCTAssertNil(read(candidate.peripheralID, 1))
        XCTAssertEqual(evidence.lastDecision, .duplicateOrOutOfOrder)
        XCTAssertNil(read("unknown", payload: Data([0, 1])))
        XCTAssertEqual(evidence.lastDecision, .unrecognizedFingerprint)
        let payload = try XCTUnwrap(Data(base64Encoded: candidate.manufacturerDataBase64))
        XCTAssertNotNil(read("new-phone", payload: payload))
        XCTAssertEqual(evidence.lastMatchMethod, .manufacturerFingerprint)
        XCTAssertNotNil(read("new-phone", 3))
        XCTAssertEqual(evidence.lastMatchMethod, .sessionFingerprintAssociation)
        let conflicting = Data(base64Encoded: BluetoothStationEvidence.candidates[1].manufacturerDataBase64)!
        XCTAssertNil(read("new-phone", 6, payload: conflicting))
        XCTAssertEqual(evidence.lastDecision, .conflictingFingerprint)
        XCTAssertNil(read("new-phone", 9))
        XCTAssertEqual(evidence.lastDecision, .unknownDevice)
    }

    func testMarkDecisionReasonsDoNotChangeDetectionRules() {
        let candidates = Array(BluetoothStationEvidence.candidates.prefix(2))
        let route = candidates.map(\.station)
        var marks = BluetoothStationMarks(sessionKey: "trip")
        func reading(_ index: Int, at seconds: Double = 0, count: Int = 1) -> BluetoothStationEvidence.Reading {
            .init(candidate: candidates[index], firstSeen: now.addingTimeInterval(seconds),
                  lastSeen: now.addingTimeInterval(seconds), count: count, rssi: -80)
        }
        XCTAssertEqual(marks.record(reading(0), sessionKey: "different"), .wrongJourney)
        XCTAssertEqual(marks.record(reading(0, count: 0), sessionKey: "trip"), .invalidReading)
        XCTAssertEqual(marks.record(reading(0), sessionKey: "trip", orderedStations: ["Broadway"]), .offRoute)
        XCTAssertEqual(marks.record(reading(0), sessionKey: "trip", orderedStations: route), .marked)
        XCTAssertEqual(marks.record(reading(0), sessionKey: "trip", orderedStations: route), .alreadyMarked)
        XCTAssertEqual(marks.record(reading(1, at: -1), sessionKey: "trip", orderedStations: route), .outOfOrder)
        XCTAssertEqual(marks.record(reading(1, at: 2), sessionKey: "trip", orderedStations: route), .marked)
        XCTAssertEqual(marks.record(reading(0, at: 4), sessionKey: "trip", orderedStations: route), .behindProgress)
        XCTAssertEqual(marks.stations(for: "trip"), Set(route))
    }

    func testRepeatedRejectedPacketsAreCountedWithoutLogFlooding() {
        var diagnostics = BluetoothTripDiagnostics()
        var logged = 0
        for index in 0..<1000 {
            let date = now.addingTimeInterval(Double(index) / 100)
            diagnostics.received(outcome: "unknownDevice", at: date)
            if diagnostics.shouldLog("unknownDevice", at: date) { logged += 1 }
        }
        XCTAssertEqual(diagnostics.callbackCount, 1000)
        XCTAssertEqual(diagnostics.outcomeCounts, ["unknownDevice": 1000])
        XCTAssertEqual(logged, 1)
        XCTAssertTrue(diagnostics.shouldLog("unknownDevice", at: now.addingTimeInterval(30)))
        XCTAssertTrue(diagnostics.shouldLog("conflictingFingerprint", at: now))
        XCTAssertTrue(diagnostics.shouldLog("unknownDevice", at: now.addingTimeInterval(-1)))
        let next = BluetoothTripDiagnostics()
        XCTAssertNotEqual(next.monitoringID, diagnostics.monitoringID)
        XCTAssertEqual(next.callbackCount, 0)
    }

    func testSummaryListsUndetectedStationsWithoutBackfilling() {
        let route = ["Broadway", "City Hall", "Franklin Square", "8th and Market"]
        XCTAssertEqual(BluetoothTripDiagnostics.undetected(orderedStations: route,
            gps: ["City Hall"], bluetooth: ["8th and Market"]), ["Broadway", "Franklin Square"])
        XCTAssertEqual(BluetoothTripDiagnostics.undetected(orderedStations: route.reversed(),
            gps: ["City Hall"], bluetooth: ["8th and Market"]), ["Franklin Square", "Broadway"])
    }

    func testStructuredBluetoothEvidenceRoundTripsAndOlderLogsStillDecode() throws {
        let legacy = DiagnosticContext(component: "app.trip", decision: .observed)
        XCTAssertNil(try JSONDecoder().decode(DiagnosticContext.self, from: JSONEncoder().encode(legacy)).bluetooth)
        var context = DiagnosticContext(component: "app.bluetooth.station-test", journeyID: "trip",
            observationTimestamp: now, decision: .rejected, rejectionReason: "offRoute")
        context.bluetooth = .init(monitoringID: "run", scanID: "scan", foreground: false,
            authorization: "allowedAlways", radioState: "poweredOn", scanning: true,
            locationUsable: false, locationTimestamp: now.addingTimeInterval(-40),
            locationAgeSeconds: 40, locationAccuracyMeters: 500, matchMethod: .manufacturerFingerprint,
            station: candidate.station, peripheralID: candidate.peripheralID, rssiDBm: -90,
            callbackCount: 1, outcomeCounts: ["offRoute": 1], lastCallbackAt: now)
        XCTAssertEqual(try JSONDecoder().decode(DiagnosticContext.self, from: JSONEncoder().encode(context)), context)
    }

    func testBluetoothNoiseDoesNotEvictScanTransitionsOrTripSummary() {
        func event(_ title: String, _ seconds: Double) -> SharedWidgetDiagnostics.Event {
            .init(id: UUID(), date: now.addingTimeInterval(seconds), title: title, detail: "test",
                context: .init(component: "app.bluetooth.station-test", journeyID: "trip", decision: .observed))
        }
        var events = [event("Bluetooth scan requested", 0), event("Bluetooth trip monitoring started", -1)]
        for index in 1...500 {
            events = ArrivalLogRetention.inserting(event("Bluetooth reading ignored", Double(index)), into: events)!
        }
        events = ArrivalLogRetention.inserting(event("Bluetooth trip summary", 501), into: events)!
        XCTAssertEqual(events.filter(ArrivalLogRetention.isBluetoothSample).count, 200)
        XCTAssertTrue(events.contains { $0.title == "Bluetooth scan requested" })
        XCTAssertTrue(events.contains { $0.title == "Bluetooth trip monitoring started" })
        XCTAssertTrue(events.contains { $0.title == "Bluetooth trip summary" })
    }
}
