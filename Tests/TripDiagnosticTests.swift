import CoreLocation
import Foundation
import XCTest
@testable import PATCOLogic

final class TripDiagnosticTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000.125)
    private var stations: [Station] {
        (0..<4).map {
            Station(id: String($0), code: String(8 + $0), name: "Stop \($0)",
                    latitude: 40 + Double($0) * 400 / 111_195, longitude: -75, zone: "6", url: "")
        }
    }
    private var geometry: PATCOTrackGeometry {
        .init(shapes: [stations.map { [$0.latitude, $0.longitude] }])
    }
    private var session: JourneyProgressSession {
        .init(key: "diagnostic-trip", deepLink: "patconext://departure?origin=0&destination=3&departure=\(base.timeIntervalSince1970)",
              originName: "Stop 0", destinationName: "Stop 3", departure: base,
              arrival: base.addingTimeInterval(360), stops: (1...3).map {
                  .init(name: "Stop \($0)", arrival: base.addingTimeInterval(Double($0) * 120))
              })
    }
    private var scheduled: [String: Date] {
        Dictionary(uniqueKeysWithValues: stations.enumerated().map {
            ($0.element.id, base.addingTimeInterval(Double($0.offset) * 120))
        })
    }
    private func fix(_ time: Double, accuracy: Double = 1414, station: Int = 1,
                     course: Double = -1, speed: Double = -1) -> CLLocation {
        CLLocation(coordinate: stations[station].coordinate, altitude: 0,
                   horizontalAccuracy: accuracy, verticalAccuracy: 1, course: course,
                   speed: speed, timestamp: base.addingTimeInterval(time))
    }
    private func context(_ time: Double, accuracy: Double = 1414) -> DiagnosticContext {
        let reading = fix(time, accuracy: accuracy)
        let state = TripLocationProgress().diagnosticState
        return .tripReading(reading, stations: stations, geometry: geometry,
            session: session, revision: 42, now: reading.timestamp, scheduled: scheduled,
            before: state, after: state, persistence: .unchanged)
    }
    private func event(_ context: DiagnosticContext, time: Double) -> SharedWidgetDiagnostics.Event {
        .init(id: UUID(), date: base.addingTimeInterval(time), title: "Trip location evidence",
              detail: "Diagnostic fixture", context: context)
    }

    func testBearingsAndCourseAreDistinctAndMissingIsNotNorth() throws {
        let origin = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        for (point, expected) in [(CLLocationCoordinate2D(latitude: 1, longitude: 0), 0.0),
                                  (.init(latitude: 0, longitude: 1), 90),
                                  (.init(latitude: -1, longitude: 0), 180),
                                  (.init(latitude: 0, longitude: -1), 270)] {
            XCTAssertEqual(try XCTUnwrap(LocationDiagnosticEvidence.bearing(from: origin, to: point)), expected, accuracy: 0.001)
        }
        XCTAssertEqual(try XCTUnwrap(LocationDiagnosticEvidence.bearing(
            from: .init(latitude: 0, longitude: 179), to: .init(latitude: 0, longitude: -179))), 90, accuracy: 0.001)
        XCTAssertNil(LocationDiagnosticEvidence.bearing(from: origin, to: origin))
        let reading = fix(120, course: 270, speed: 8)
        let evidence = LocationDiagnosticEvidence(reading, stations: stations, geometry: geometry, now: reading.timestamp)
        XCTAssertEqual(evidence.courseDegrees, 270)
        XCTAssertEqual(evidence.speedMetersPerSecond, 8)
        XCTAssertEqual(evidence.nearestStations.count, 3)
        XCTAssertEqual(evidence.nearestStations.first?.id, "1")
        XCTAssertNil(evidence.nearestStations.first?.bearingToStationDegrees)
        XCTAssertEqual(try XCTUnwrap(evidence.trackAlongMeters), 400, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(evidence.trackOffsetMeters), 0, accuracy: 0.001)
        XCTAssertNil(context(120).location?.courseDegrees)
        XCTAssertNil(context(120).location?.speedMetersPerSecond)
    }

    func testInvalidSensorValuesStillEncodeAndExportWithSubsecondTiming() throws {
        let reading = fix(120, accuracy: .nan, course: .nan, speed: .nan)
        let evidence = LocationDiagnosticEvidence(reading, stations: stations, geometry: geometry,
                                                   now: reading.timestamp.addingTimeInterval(1.25))
        XCTAssertNil(evidence.horizontalAccuracyMeters)
        XCTAssertNil(evidence.courseDegrees)
        XCTAssertNil(evidence.speedMetersPerSecond)
        XCTAssertEqual(evidence.ageSeconds, 1.25)
        XCTAssertNoThrow(try JSONEncoder().encode(evidence))
        let invalid = CLLocation(coordinate: .init(latitude: 100, longitude: 0), altitude: 0,
            horizontalAccuracy: -1, verticalAccuracy: -1, course: -1, speed: -1, timestamp: base)
        let missing = LocationDiagnosticEvidence(invalid, stations: stations, geometry: geometry, now: base)
        XCTAssertNil(missing.latitude)
        XCTAssertNil(missing.longitude)
        XCTAssertNil(missing.horizontalAccuracyMeters)
        XCTAssertNil(missing.trackAlongMeters)
        XCTAssertTrue(missing.nearestStations.isEmpty)
        var value = context(120)
        value.location = evidence
        let line = event(value, time: 122).exportLine
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(line.utf8)))
        XCTAssertTrue(line.contains(".125Z"))
        XCTAssertTrue(line.contains(".375Z"))
        XCTAssertFalse(line.contains("\n"))
    }

    func testOldContextsDecodeWithoutInventingBuildOrLocation() throws {
        let old = Data(#"{"schemaVersion":1,"component":"app.station","confidence":"unknown","decision":"rejected"}"#.utf8)
        let decoded = try JSONDecoder().decode(DiagnosticContext.self, from: old)
        XCTAssertNil(decoded.appBuild)
        XCTAssertNil(decoded.osVersion)
        XCTAssertNil(decoded.location)
        XCTAssertNil(decoded.trip)
        var current = context(120)
        current.appVersion = "1.4.0"
        current.appBuild = "test-build"
        current.trackingSession = session
        let roundTrip = try JSONDecoder().decode(DiagnosticContext.self, from: JSONEncoder().encode(current))
        XCTAssertEqual(roundTrip, current)
        XCTAssertEqual(roundTrip.trackingSession?.stops.count, 3)
        XCTAssertNotNil(roundTrip.osVersion)
    }

    func testCoarseRetentionKeepsShortGapsButSuppressesIdenticalRepeats() throws {
        var events: [SharedWidgetDiagnostics.Event] = []
        for time in [120.0, 123.27, 123.4, 151.377] {
            events = try XCTUnwrap(ArrivalLogRetention.inserting(event(context(time), time: time), into: events))
        }
        XCTAssertEqual(events.count, 4, "Sub-five-second fixes must not disappear from an underground replay")
        XCTAssertNil(ArrivalLogRetention.inserting(event(context(151.377), time: 160), into: events))
        XCTAssertNotNil(ArrivalLogRetention.inserting(event(context(140), time: 161), into: events), "Keep out-of-order input for diagnosis")
        let precise = event(context(200, accuracy: 5), time: 200)
        XCTAssertNil(ArrivalLogRetention.inserting(event(context(201, accuracy: 5), time: 201), into: [precise]))
        var progress = TripLocationProgress()
        let reading = fix(201, accuracy: 5)
        progress.observe(reading, stations: stations, geometry: geometry, departure: base,
            arrival: session.arrival, now: reading.timestamp, stationArrivals: scheduled)
        let changed = DiagnosticContext.tripReading(reading, stations: stations, geometry: geometry,
            session: session, revision: 42, now: reading.timestamp, scheduled: scheduled,
            before: TripLocationProgress().diagnosticState, after: progress.diagnosticState, persistence: .committed)
        XCTAssertNotNil(ArrivalLogRetention.inserting(event(changed, time: 201), into: [precise]))
    }

    func testTripEvidenceBudgetCannotEvictTransitions() throws {
        let template = context(120)
        let oldReadings = (0..<1005).map { event(template, time: Double($0)) }
        let transitions = (0..<400).map { index in
            SharedWidgetDiagnostics.Event(id: UUID(), date: base, title: "Transition \(index)", detail: "Preserve")
        }
        let retained = try XCTUnwrap(ArrivalLogRetention.inserting(event(context(200), time: 2000),
                                                                  into: oldReadings + transitions))
        XCTAssertEqual(retained.filter(ArrivalLogRetention.isTripEvidence).count, 1000)
        XCTAssertEqual(retained.filter { !ArrivalLogRetention.isTripEvidence($0) }.count, 400)
    }

    @MainActor
    func testStoreCapturesTripEvidenceAndStopsAfterCancellation() async throws {
        let (routes, defaults) = try fixture()
        var now = base
        var events: [SharedWidgetDiagnostics.Event] = []
        let store = TripProgressStore(defaults: defaults, routes: routes, geometry: geometry,
            recordDiagnostic: { title, detail, context in
                events.append(.init(id: UUID(), date: now, title: title, detail: detail, context: context))
            }, now: { now })
        await store.record(fix(0), stations: stations)
        XCTAssertTrue(events.isEmpty, "Do not record coordinates without active tracking")
        await store.begin(session)
        let startup = try XCTUnwrap(events.last?.context)
        XCTAssertEqual(startup.trackingSession, session)
        XCTAssertNotNil(startup.routeRevision)
        XCTAssertNil(startup.location)
        await store.record(fix(0, accuracy: 5, station: 0), stations: stations)
        let precise = try XCTUnwrap(events.last { $0.title == "Trip location evidence" }?.context)
        XCTAssertEqual(precise.confidence, .precise)
        XCTAssertEqual(precise.trip?.persistence, .committed)
        for time in [120.0, 123.27, 151.377] {
            now = base.addingTimeInterval(time + 0.5)
            await store.record(fix(time), stations: stations)
        }
        let contexts = events.filter { $0.title == "Trip location evidence" }.compactMap(\.context)
        XCTAssertEqual(contexts.count, 4)
        XCTAssertEqual(contexts[1].trip?.before.candidateReadingCount, nil)
        XCTAssertEqual(contexts[1].trip?.after.candidateReadingCount, 1)
        XCTAssertEqual(contexts[1].location?.latitude, stations[1].latitude)
        XCTAssertEqual(contexts[1].location?.ageSeconds, 0.5)
        XCTAssertEqual(contexts[2].trip?.after.candidateReadingCount, 2)
        XCTAssertEqual(try XCTUnwrap(contexts[2].trip?.candidateGapSeconds), 3.27, accuracy: 0.001)
        XCTAssertEqual(contexts[3].confidence, .estimated)
        XCTAssertEqual(contexts[3].trip?.after.inferredStationIDs, ["1"])
        XCTAssertEqual(contexts[3].trip?.scheduledArrivals, scheduled)
        XCTAssertEqual(contexts[3].trip?.orderedStationIDs, ["0", "1", "2", "3"])
        XCTAssertEqual(contexts[3].trip?.persistence, .committed)
        XCTAssertEqual(contexts[3].routeRevision, startup.routeRevision)
        await store.record(fix(151.377), stations: stations)
        XCTAssertEqual(events.last?.context?.rejectionReason, "Duplicate location reading")
        await store.record(fix(140), stations: stations)
        XCTAssertEqual(events.last?.context?.rejectionReason, "Out-of-order location reading")
        _ = await routes.cancel(session.key)
        let count = events.count
        now = base.addingTimeInterval(160)
        await store.record(fix(160), stations: stations)
        XCTAssertEqual(events.count, count)
        await store.begin(session)
        XCTAssertEqual(events.last?.context?.decision, .rejected,
                       "A matching key alone must not label a cancelled journey as active")
    }

    @MainActor
    func testFailedSaveIsNotLoggedAsAcceptedDetection() async throws {
        var (routes, defaults) = try fixture()
        routes.save = { _, _, _ in nil }
        var contexts: [DiagnosticContext] = []
        let store = TripProgressStore(defaults: defaults, routes: routes, geometry: geometry,
            recordDiagnostic: { _, _, context in contexts.append(context) }, now: { self.base })
        await store.begin(session)
        await store.record(fix(0, accuracy: 5, station: 0), stations: stations)
        let evidence = try XCTUnwrap(contexts.last)
        XCTAssertEqual(evidence.trip?.persistence, .failed)
        XCTAssertEqual(evidence.decision, .rejected)
        XCTAssertEqual(evidence.confidence, .unknown)
        XCTAssertTrue(evidence.rejectionReason?.contains("not published") == true)
        XCTAssertEqual(evidence.trip?.after.detectedStationIDs, ["0"], "Retain the attempted result for debugging")
        XCTAssertTrue(store.progress.detectedStationIds.isEmpty)
    }

    @MainActor
    private func fixture() throws -> (JourneyRouteStore, UserDefaults) {
        let name = "patco-trip-diagnostics-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        _ = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "0", destinationId: "3",
            manual: true, now: base, directory: directory))
        return (.live(directory: directory), defaults)
    }
}
