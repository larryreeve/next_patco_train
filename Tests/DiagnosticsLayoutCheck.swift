#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import XCTest
import Foundation
import CoreLocation

struct DiagnosticsLayoutCheck {
    static func run() throws {
        let source = try String(contentsOfFile: "NextPATCOTrain/InformationViews.swift", encoding: .utf8)
        let view = source.components(separatedBy: "private struct LocationDiagnosticsView: View {")[1]
            .components(separatedBy: "private enum DiagnosticReportKind")[0]
        XCTAssertTrue(source.contains(".fullScreenCover(isPresented: $showLiveLocationDiagnostics)"))
        XCTAssertTrue(view.contains("Close location diagnostics"))
        XCTAssertTrue(view.contains("ViewThatFits(in: .vertical)"))
        XCTAssertTrue(view.contains("ScrollView { readings }"), "Large text must remain accessible")
        XCTAssertTrue(!view.contains("maxHeight: 290") && !view.contains("minHeight: 220"))
        XCTAssertTrue(view.contains(".frame(maxWidth: .infinity, maxHeight: .infinity)"))
        for label in ["Precise Location", "Latitude", "Longitude", "Accuracy radius", "Speed", "Reading time", "Reading quality", "Reading age", "Follow location"] {
            XCTAssertTrue(view.contains("\"\(label)\""), "Missing diagnostic: \(label)")
        }
        XCTAssertTrue(view.contains("monitor.stop()"), "Full-screen dismissal must still stop diagnostic tracking")
        XCTAssertTrue(view.contains("let span = 350.0"), "Accuracy changes must not zoom out from the streets")
        XCTAssertTrue(view.contains("LabeledContent(\"Nearest station\")"))
        XCTAssertTrue(source.contains("Coordinates are recorded only while trip tracking is active."))
        XCTAssertTrue(source.contains("Arrival exports include location history."))
        for title in ["Activity", "Live tools", "Reports", "Experimental features", "Build"] {
            XCTAssertTrue(source.contains("diagnosticsHeading(\"\(title)\")"))
        }
        let row = try XCTUnwrap(source.components(separatedBy: "private func diagnosticsRow(").dropFirst().first)
            .components(separatedBy: "private func aboutLinkRow(")[0]
        XCTAssertTrue(row.contains(".frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)"))
        XCTAssertTrue(source.contains("Widget activity omits coordinates."))
        XCTAssertFalse(source.contains("No coordinates are recorded."))
        XCTAssertFalse(source.contains("The latest 500 arrival and location events"))
        let titlePosition = try XCTUnwrap(source.range(of: ".accessibilityIdentifier(\"information.title\")"))
        let diagnosticsPosition = try XCTUnwrap(source.range(of: "if showDiagnostics {"))
        let reviewPosition = try XCTUnwrap(source.range(of: "title: \"Write a review\""))
        XCTAssertLessThan(titlePosition.lowerBound, diagnosticsPosition.lowerBound)
        XCTAssertLessThan(diagnosticsPosition.lowerBound, reviewPosition.lowerBound,
                          "Enabled diagnostics must be directly below the title card, before other information")
        XCTAssertEqual(source.components(separatedBy: "if showDiagnostics {").count, 2)
        XCTAssertTrue(source.contains("BluetoothSurveyView(stations: stations)"))
        let survey = try String(contentsOfFile: "NextPATCOTrain/BluetoothSurveyView.swift", encoding: .utf8)
        XCTAssertTrue(survey.contains(".onDisappear { survey.stop"))
        XCTAssertTrue(survey.contains("if phase != .active { survey.stop"))
        XCTAssertTrue(survey.contains("guard scanning else { return }"))
        XCTAssertTrue(survey.contains("static let captureLimit = 250_000"))
        XCTAssertTrue(survey.contains("eventCount < Self.captureLimit"))
        XCTAssertTrue(survey.hasPrefix("#if PATCO_BLUETOOTH_ENABLED"))
        XCTAssertFalse(survey.contains("central.connect("))
        XCTAssertFalse(survey.contains("TripProgressStore"))
        XCTAssertTrue(survey.contains("Unknown-UUID iBeacons may not appear"))
        XCTAssertTrue(survey.contains("NWPathMonitor(requiredInterfaceType: .cellular)"))
        XCTAssertTrue(survey.contains("self.sessionID == generation"), "Old callbacks must not leak into a new survey")
        XCTAssertTrue(survey.contains("monitor.cancel()"))
        XCTAssertTrue(survey.contains("record(\"networkPath\""))
        XCTAssertTrue(survey.contains(".disabled(!survey.requested || stationID.isEmpty)"))
        let station = Station(id: "test", code: "14", name: "Test Station", latitude: 39.95,
                              longitude: -75.16, zone: "6", url: "")
        let now = Date()
        func location(offset: Double = 0, accuracy: Double = 10, age: Double = 0) -> CLLocation {
            CLLocation(coordinate: .init(latitude: station.latitude + offset / 111195, longitude: station.longitude),
                       altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 1,
                       timestamp: now.addingTimeInterval(-age))
        }
        XCTAssertTrue(LocationDiagnosticFormatting.nearbyStation(location(), stations: [station], now: now) == "Test Station")
        XCTAssertTrue(LocationDiagnosticFormatting.nearbyStation(location(accuracy: 1414), stations: [station], now: now) == "Test Station (estimated)")
        XCTAssertTrue(LocationDiagnosticFormatting.nearbyStation(location(offset: 200), stations: [station], now: now) == "None")
        XCTAssertTrue(LocationDiagnosticFormatting.nearbyStation(location(age: 31), stations: [station], now: now) == "Unavailable")
        XCTAssertTrue(LocationDiagnosticFormatting.nearbyStation(nil, stations: [station], now: now) == "Unavailable")
        print("Diagnostics layout checks passed")
    }
}
