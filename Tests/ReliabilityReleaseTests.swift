import CoreLocation
import Foundation
import XCTest
@testable import PATCOLogic

final class ReliabilityReleaseTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_900_000_000)

    private func event(_ title: String, seconds: Double, revision: Int = 1,
                       reason: String? = nil) -> SharedWidgetDiagnostics.Event {
        .init(id: UUID(), date: date.addingTimeInterval(seconds), title: title, detail: "sample",
              context: .init(component: "test", journeyID: "trip", routeRevision: revision,
                             decision: title == "Arrival decision" ? .pending : .accepted,
                             rejectionReason: reason))
    }

    func testLogPreservesTransitionsAcrossFullTripOfGPSNoise() {
        let station = event("Current station confirmed", seconds: 0)
        var events = [station]
        for second in 1...3600 {
            for title in ["Location reading", "Destination arrival pending", "Arrival decision"] {
                events = ArrivalLogRetention.inserting(event(title, seconds: Double(second)), into: events) ?? events
            }
        }
        XCTAssertEqual(events.filter(ArrivalLogRetention.isSample).count, 100)
        XCTAssertTrue(events.contains { $0.id == station.id })
        for second in 3601...4100 {
            events = ArrivalLogRetention.inserting(event("Route changed", seconds: Double(second)), into: events) ?? events
        }
        XCTAssertEqual(events.count, 500)
        XCTAssertEqual(events.first?.date, date.addingTimeInterval(4100))
    }

    func testLogSamplesRepetitionsButKeepsChangedDecisionsAndRouteRevisions() {
        let original = event("Arrival decision", seconds: 0, reason: "outside")
        XCTAssertNil(ArrivalLogRetention.inserting(event("Arrival decision", seconds: 1, reason: "outside"), into: [original]))
        XCTAssertNotNil(ArrivalLogRetention.inserting(event("Arrival decision", seconds: 15, reason: "outside"), into: [original]))
        XCTAssertNotNil(ArrivalLogRetention.inserting(event("Arrival decision", seconds: 1, reason: "stale"), into: [original]))
        XCTAssertNotNil(ArrivalLogRetention.inserting(event("Arrival decision", seconds: 1, revision: 2, reason: "outside"), into: [original]))
        XCTAssertNotNil(ArrivalLogRetention.inserting(event("Arrival completed", seconds: 1), into: [original]))
        let changed = event("Arrival decision", seconds: 1, reason: "stale")
        XCTAssertNotNil(ArrivalLogRetention.inserting(event("Arrival decision", seconds: 2, reason: "outside"),
                                                      into: [changed, original]))
    }

    private func reading(station: Station, distance: Double, accuracy: Double, at date: Date) -> CLLocation {
        let coordinate = CLLocationCoordinate2D(latitude: station.coordinate.latitude + distance / 111_111,
                                               longitude: station.coordinate.longitude)
        return CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: accuracy,
                          verticalAccuracy: 1, course: -1, speed: 10, timestamp: date)
    }

    private func stations() throws -> [Station] {
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        return PATCOScheduleStore(feed: feed).stations
    }

    func testHaddonfieldBoundaryReplayRetainsContextNotPresence() throws {
        let station = try XCTUnwrap(try stations().first { $0.name == "Haddonfield" })
        // Distances and accuracies from November 19; coordinates reconstructed along one axis.
        let samples: [(Double, Double, Double, Bool)] = [
            (0, 136, 9, true), (1, 141, 10, false), (2, 144, 11, false),
            (3, 146, 11, false), (4, 138, 10, true)
        ]
        var lastConfirmed: Date?
        for (seconds, distance, accuracy, present) in samples {
            let now = date.addingTimeInterval(seconds)
            let location = reading(station: station, distance: distance, accuracy: accuracy, at: now)
            XCTAssertEqual(LocationGuidancePolicy.isAtStation(location, station: station.location, now: now), present)
            if present { lastConfirmed = now }
            XCTAssertTrue(TemporaryStationSelectionPolicy.shouldRetain(location: location,
                station: station.location, lastConfirmedAt: lastConfirmed, now: now))
        }
        let outside = reading(station: station, distance: 170, accuracy: 3, at: date.addingTimeInterval(5))
        XCTAssertFalse(TemporaryStationSelectionPolicy.shouldRetain(location: outside,
            station: station.location, lastConfirmedAt: lastConfirmed, now: outside.timestamp))
        for (age, accuracy, timestampOffset) in [(16.0, 10.0, 16.0), (5, 100, 5), (5, 10, -1), (5, 10, 6)] {
            let location = reading(station: station, distance: 145, accuracy: accuracy,
                                   at: date.addingTimeInterval(timestampOffset))
            XCTAssertFalse(TemporaryStationSelectionPolicy.shouldRetain(location: location,
                station: station.location, lastConfirmedAt: date, now: date.addingTimeInterval(age)))
        }
    }

    func testStationSelectionAndWidgetStaleWritesPreserveJourneyInBothDirections() throws {
        let stations = try stations()
        for (origin, destination) in [("14", "2"), ("2", "14")] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: origin, destinationId: destination,
                manual: true, now: date, directory: directory))
            let session = JourneyProgressSession(key: "trip", deepLink:
                "patconext://departure?origin=\(origin)&destination=\(destination)&departure=\(date.timeIntervalSince1970)",
                originName: origin, destinationName: destination, departure: date,
                arrival: date.addingTimeInterval(1800), stops: [])
            _ = SharedRouteCoordinator.beginJourney(session, expectedRevision: route.revision,
                now: date, directory: directory, explicitRestart: true, stationIds: stations.map(\.id))
            var current = route
            for stationId in (origin == "14" ? ["5", "4"] : ["4", "5"]) {
                current = try XCTUnwrap(SharedRouteCoordinator.selectStationDepartures(expectedRevision: current.revision,
                    originId: stationId, destinationId: destination, stations: stations, automatic: true,
                    now: date.addingTimeInterval(60), directory: directory))
                XCTAssertEqual(current.journey?.key, "trip")
                XCTAssertEqual(current.destinationId, destination)
                current = try XCTUnwrap(SharedRouteCoordinator.restoreStationRoute(expectedRevision: current.revision,
                    now: date.addingTimeInterval(90), directory: directory))
                XCTAssertEqual(current.originId, origin)
                XCTAssertEqual(current.journey?.state, .tracking)
            }
            // A widget completion from an old revision cannot reverse the current route.
            let stale = SharedRouteCoordinator.reverse(expectedRevision: route.revision,
                now: date.addingTimeInterval(100), directory: directory)
            XCTAssertEqual(stale?.revision, current.revision)
            _ = SharedRouteCoordinator.cancelJourney(key: "trip", directory: directory)
            _ = SharedRouteCoordinator.saveJourneyProgress(TripLocationProgress(), key: "trip",
                now: date.addingTimeInterval(110), directory: directory)
            let recovered = SharedRouteCoordinator.expireJourney(now: date.addingTimeInterval(120), directory: directory)
            XCTAssertEqual(recovered?.journey?.state, .cancelled)
            XCTAssertEqual(recovered?.destinationId, destination)
        }
    }

    func testWestmontToHaddonfieldProgressSurvivesDuplicateAndDelayedReadings() throws {
        let all = try stations()
        let ordered = try ["15/16th and Locust", "Westmont", "Haddonfield", "Woodcrest", "Ashland"].map { name in
            try XCTUnwrap(all.first { $0.name == name })
        }
        let geometry = PATCOTrackGeometry(shapes: [ordered.map { [$0.latitude, $0.longitude] }])
        var progress = TripLocationProgress()
        // Station sequence and relative timing from the excerpt; station-center fixes are synthetic.
        for (index, seconds) in [(1, 0.0), (1, 30), (1, 61), (2, 112), (2, 142)] {
            let now = date.addingTimeInterval(seconds)
            let fix = reading(station: ordered[index], distance: 0, accuracy: 10, at: now)
            let previous = progress.completedStationIds
            progress.observe(fix, stations: ordered, geometry: geometry, departure: date,
                             arrival: date.addingTimeInterval(600), now: now)
            XCTAssertTrue(previous.isSubset(of: progress.completedStationIds))
            XCTAssertTrue(progress.detectedStationIds.contains(ordered[index].id))
            let accepted = progress
            progress.observe(fix, stations: ordered, geometry: geometry, departure: date,
                             arrival: date.addingTimeInterval(600), now: now)
            XCTAssertEqual(progress, accepted)
        }
        let accepted = progress
        let delayed = reading(station: ordered[1], distance: 0, accuracy: 5, at: date.addingTimeInterval(60))
        progress.observe(delayed, stations: ordered, geometry: geometry, departure: date,
                         arrival: date.addingTimeInterval(600), now: date.addingTimeInterval(150))
        XCTAssertEqual(progress, accepted)
        XCTAssertFalse(progress.completedStationIds.contains(ordered.last!.id))
        let restored = try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(progress))
        XCTAssertEqual(restored, progress)
    }
}
