#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import CoreLocation
import Foundation
import XCTest

final class UndergroundPassageTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func fix(_ point: CLLocationCoordinate2D, time: Double, accuracy: Double = 1414,
                     speed: Double = -1) -> CLLocation {
        CLLocation(coordinate: point, altitude: 0, horizontalAccuracy: accuracy,
                   verticalAccuracy: 1, course: -1, speed: speed, timestamp: base.addingTimeInterval(time))
    }

    private func record(_ progress: inout TripLocationProgress, _ reading: CLLocation,
                        stations: [Station], geometry: PATCOTrackGeometry?, age: Double = 0,
                        timing: Bool = true, interval: Double = 120) {
        let scheduled = timing ? Dictionary(uniqueKeysWithValues: stations.enumerated().map {
            ($0.element.id, base.addingTimeInterval(Double($0.offset) * interval))
        }) : [:]
        progress.observe(reading, stations: stations, geometry: geometry,
                         departure: base.addingTimeInterval(-60), arrival: base.addingTimeInterval(1800),
                         now: reading.timestamp.addingTimeInterval(age), stationArrivals: scheduled)
    }

    private func restore(_ progress: TripLocationProgress) throws -> TripLocationProgress {
        try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(progress))
    }

    private func point(along: Double, route: [CLLocationCoordinate2D]) throws -> CLLocationCoordinate2D {
        var remaining = along
        for (a, b) in zip(route, route.dropFirst()) {
            let length = CLLocation(latitude: a.latitude, longitude: a.longitude)
                .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
            if remaining <= length {
                let fraction = remaining / length
                return .init(latitude: a.latitude + (b.latitude - a.latitude) * fraction,
                             longitude: a.longitude + (b.longitude - a.longitude) * fraction)
            }
            remaining -= length
        }
        XCTFail("Test point outside route")
        return try XCTUnwrap(route.last)
    }

    func testEastboundSparseReadingsMarkLocustStopsBeforeEighthConfirmation() throws {
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let geometry = try JSONDecoder().decode(PATCOTrackGeometry.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_tracks.json")))
        let stations = try (2...14).reversed().map { code in
            try XCTUnwrap(feed.stops.first { $0.code == String(code) })
        }
        let route = geometry.route(from: stations[0].location, to: stations.last!.location)
        var progress = TripLocationProgress()
        for time in [-20.0, -14, 0] {
            record(&progress, fix(stations[0].coordinate, time: time, accuracy: 152),
                   stations: stations, geometry: geometry, interval: 60)
        }
        let anchor = progress.arrivalAnchorAt
        // Nov 24 5:34:15 (141 m from 12/13th), then 5:34:53 (313 m from 8th).
        // Bearings were not logged. These are synthetic corridor positions, not
        // an exact replay; a corresponding off-track reading must be rejected.
        let locustAlong = try XCTUnwrap(PATCOTrackGeometry.projection(of: stations[1].location, onto: route)).along
        let locustPoint = try point(along: locustAlong + 141, route: route)
        let locust = fix(locustPoint, time: 133, accuracy: 836)
        XCTAssertEqual(locust.distance(from: stations[1].location), 141, accuracy: 3)
        record(&progress, locust, stations: stations, geometry: geometry, interval: 60)
        XCTAssertFalse(progress.completedStationIds.contains(stations[1].id))
        progress = try restore(progress)
        let eighthAlong = try XCTUnwrap(PATCOTrackGeometry.projection(of: stations[3].location, onto: route)).along
        var towardEighth = try point(along: eighthAlong - 319, route: route)
        towardEighth.longitude += 80 / (111_195 * cos(towardEighth.latitude * .pi / 180))
        let later = fix(towardEighth, time: 171)
        XCTAssertEqual(later.distance(from: stations[3].location), 313, accuracy: 15)
        XCTAssertEqual(stations.min { later.distance(from: $0.location) < later.distance(from: $1.location) }?.code, "11")
        var offTrack = progress
        var displaced = towardEighth
        displaced.longitude += 400 / (111_195 * cos(displaced.latitude * .pi / 180))
        record(&offTrack, fix(displaced, time: 171), stations: stations, geometry: geometry, interval: 60)
        XCTAssertFalse(offTrack.completedStationIds.contains(stations[1].id))
        record(&progress, later, stations: stations, geometry: geometry, interval: 60)
        XCTAssertTrue(progress.completedStationIds.contains(stations[1].id),
            "12/13th supported after departure: \(progress.undergroundStatus ?? "no status")")
        XCTAssertTrue(progress.completedStationIds.contains(stations[2].id), "9/10th inferred along the traveled segment")
        XCTAssertFalse(progress.completedStationIds.contains(stations[3].id), "No arrival at 8th from a between-stop fix")
        XCTAssertTrue(progress.detectedStationIds.isEmpty)
        XCTAssertNil(progress.observedDepartureTimes)
        XCTAssertEqual(progress.arrivalAnchorAt, anchor)
        XCTAssertTrue(progress.undergroundStatus?.contains("forward track evidence") == true)
        XCTAssertEqual(try restore(progress), progress)
    }

    func testPassageSafeguardsInBothDirections() throws {
        for reversed in [false, true] {
            let raw = (0..<6).map { index in
                Station(id: String(index), code: String(8 + index), name: "Stop \(index)",
                        latitude: 40 + Double(index) * 400 / 111_195, longitude: -75, zone: "6", url: "")
            }
            let route = reversed ? Array(raw.reversed()) : raw
            let geometry = PATCOTrackGeometry(shapes: [raw.map { [$0.latitude, $0.longitude] }])
            let direction = reversed ? -1.0 : 1.0
            func coordinate(_ meters: Double, east: Double = 0) -> CLLocationCoordinate2D {
                .init(latitude: route[0].latitude + direction * meters / 111_195,
                      longitude: -75 + east / (111_195 * cos(40 * .pi / 180)))
            }
            for scenario in ["valid", "moving train", "stationary", "backward", "jump", "too fast",
                             "short span", "expired", "duplicate", "out of order", "stale", "future",
                             "inaccurate", "invalid speed", "off track", "no geometry", "no timing",
                             "no anchor", "old anchor", "surface crossing", "route changed", "conflict"] {
                var stations = route
                if scenario == "surface crossing" {
                    let s = stations[1]
                    stations[1] = Station(id: s.id, code: "2", name: s.name, latitude: s.latitude,
                                          longitude: s.longitude, zone: s.zone, url: s.url)
                }
                var progress = TripLocationProgress()
                if scenario != "no anchor" {
                    record(&progress, fix(stations[0].coordinate, time: 0, accuracy: 5, speed: 0),
                           stations: stations, geometry: nil)
                }
                let start = scenario == "old anchor" ? 601.0 : 120
                let selectedGeometry = scenario == "no geometry" ? nil : geometry
                // Seed 100 m before stop 1; no arrival or passage from this fix alone.
                record(&progress, fix(coordinate(300), time: start), stations: stations,
                       geometry: selectedGeometry, timing: scenario != "no timing")
                XCTAssertFalse(progress.completedStationIds.contains(stations[1].id), scenario)
                progress = try restore(progress)
                if scenario == "conflict" {
                    record(&progress, fix(coordinate(100), time: start + 10),
                           stations: stations, geometry: geometry)
                }
                if scenario == "route changed" {
                    let s = stations[0]
                    stations[0] = Station(id: "changed", code: s.code, name: s.name,
                        latitude: s.latitude, longitude: s.longitude, zone: s.zone, url: s.url)
                }
                let gap = scenario == "duplicate" ? 0.0 : scenario == "out of order" ? -1
                    : scenario == "short span" ? 4 : scenario == "expired" ? 181 : 30
                let distance = scenario == "stationary" ? 300.0 : scenario == "backward" ? 100
                    : scenario == "jump" ? 1950 : 650
                record(&progress, fix(coordinate(distance, east: scenario == "off track" ? 200 : 0),
                    time: start + gap, accuracy: scenario == "inaccurate" ? 2500 : 1414,
                    speed: scenario == "too fast" ? 45 : scenario == "invalid speed" ? .nan
                        : scenario == "moving train" || scenario == "stationary" ? 15 : -1),
                    stations: stations, geometry: selectedGeometry,
                    age: scenario == "stale" ? 16 : scenario == "future" ? -1 : 0,
                    timing: scenario != "no timing")
                let accepted = scenario == "valid" || scenario == "moving train"
                XCTAssertEqual(progress.completedStationIds.contains(stations[1].id), accepted,
                               "\(scenario), reversed \(reversed)")
                if accepted {
                    XCTAssertTrue(progress.undergroundStatus?.contains("forward track evidence") == true)
                }
                XCTAssertFalse(progress.completedStationIds.contains(stations.last!.id), scenario)
                XCTAssertFalse(progress.detectedStationIds.contains(stations[1].id), scenario)
                XCTAssertNil(progress.observedDepartureTimes, scenario)
                XCTAssertEqual(progress.arrivalAnchorAt, scenario == "no anchor" ? nil : base, scenario)
            }
        }
    }

    func testWestboundCityHallCanBeEstimatedFromLaterTunnelExitEvidence() throws {
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let geometry = try JSONDecoder().decode(PATCOTrackGeometry.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_tracks.json")))
        let stations = try (2...14).map { code in try XCTUnwrap(feed.stops.first { $0.code == String(code) }) }
        let ferry = try XCTUnwrap(stations.first { $0.code == "7" })
        let city = try XCTUnwrap(stations.first { $0.code == "9" })
        let route = geometry.route(from: stations[0].location, to: stations.last!.location)
        let cityAlong = try XCTUnwrap(PATCOTrackGeometry.projection(of: city.location, onto: route)).along
        var progress = TripLocationProgress()
        record(&progress, fix(ferry.coordinate, time: 0, accuracy: 5, speed: 0),
               stations: stations, geometry: geometry)
        // Sparse variant of the morning log: a City Hall candidate, then a point
        // farther along the route. Omit intervening dwell fixes to test passage.
        record(&progress, fix(try point(along: cityAlong + 54, route: route), time: 330),
               stations: stations, geometry: geometry)
        XCTAssertFalse(progress.completedStationIds.contains(city.id))
        progress = try restore(progress)
        record(&progress, fix(try point(along: cityAlong + 693, route: route), time: 407),
               stations: stations, geometry: geometry)
        XCTAssertTrue(progress.completedStationIds.contains(city.id))
        XCTAssertFalse(progress.detectedStationIds.contains(city.id))
        XCTAssertEqual(progress.arrivalAnchorStationId, ferry.id)
        XCTAssertEqual(progress.arrivalAnchorAt, base)
        XCTAssertNil(progress.observedDepartureTimes)
        XCTAssertFalse(progress.completedStationIds.contains(stations.last!.id))
        XCTAssertTrue(progress.undergroundStatus?.contains("forward track evidence") == true)
    }

    @MainActor
    func testPendingPassagePersistsThroughStoreRelaunch() async throws {
        let name = "underground-passage-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: name)
        }
        let stations: [Station] = (0..<4).map { index -> Station in
            let latitude = 40.0 + Double(index) * (400.0 / 111_195.0)
            return Station(id: String(10 + index), code: String(10 + index), name: "Stop \(index)",
                    latitude: latitude, longitude: -75, zone: "6", url: "")
        }
        let geometry = PATCOTrackGeometry(shapes: [stations.map { [$0.latitude, $0.longitude] }])
        _ = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "10", destinationId: "13",
            manual: true, now: base, directory: directory))
        let routes = JourneyRouteStore.live(directory: directory)
        var now = base
        let stops: [JourneyProgressSession.Stop] = stations.dropFirst().enumerated().map { offset, station in
            let arrival = base.addingTimeInterval(Double(offset + 1) * 120.0)
            return JourneyProgressSession.Stop(name: station.name, arrival: arrival)
        }
        let session = JourneyProgressSession(key: name,
            deepLink: "patconext://departure?origin=10&destination=13&departure=\(base.timeIntervalSince1970)",
            originName: stations[0].name, destinationName: stations[3].name, departure: base,
            arrival: base.addingTimeInterval(600), stops: stops)
        let store = TripProgressStore(defaults: defaults, routes: routes, geometry: geometry, now: { now })
        await store.begin(session)
        await store.record(fix(stations[0].coordinate, time: 0, accuracy: 5, speed: 0), stations: stations)
        var before = stations[1].coordinate
        before.latitude -= 100 / 111_195
        now = base.addingTimeInterval(120)
        await store.record(fix(before, time: 120), stations: stations)
        XCTAssertEqual(store.progress.undergroundPassageEvidenceAt, now)
        let persisted = await routes.current()?.journeyProgress
        XCTAssertEqual(persisted, store.progress, "Pending evidence must be committed, not just kept in memory")
        let restarted = TripProgressStore(defaults: defaults, routes: routes, geometry: geometry, now: { now })
        await restarted.synchronize()
        XCTAssertEqual(restarted.progress, store.progress)
        var after = stations[1].coordinate
        after.latitude += 250 / 111_195
        now = base.addingTimeInterval(150)
        await restarted.record(fix(after, time: 150), stations: stations)
        XCTAssertTrue(restarted.progress.completedStationIds.contains(stations[1].id))
        XCTAssertFalse(restarted.progress.detectedStationIds.contains(stations[1].id))
        XCTAssertEqual(restarted.session?.state, .tracking)
        let completed = await routes.current()?.journeyProgress
        XCTAssertEqual(completed, restarted.progress)
    }

    func testTimeAloneAndLegacyStateCannotProducePassage() throws {
        let stations = (0..<4).map { index in
            Station(id: String(index), code: String(10 + index), name: "Stop \(index)",
                    latitude: 40 + Double(index) * 400 / 111_195, longitude: -75, zone: "6", url: "")
        }
        let geometry = PATCOTrackGeometry(shapes: [stations.map { [$0.latitude, $0.longitude] }])
        var progress = TripLocationProgress()
        record(&progress, fix(stations[0].coordinate, time: 0, accuracy: 5, speed: 0),
               stations: stations, geometry: nil)
        var first = stations[1].coordinate
        first.latitude -= 100 / 111_195
        record(&progress, fix(first, time: 120), stations: stations, geometry: geometry)
        let saved = progress
        _ = progress.undergroundProjection(stations: stations, scheduled: [:], now: base.addingTimeInterval(400))
        XCTAssertEqual(progress, saved)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(progress)) as? [String: Any])
        legacy.removeValue(forKey: "passageSample")
        progress = try JSONDecoder().decode(TripLocationProgress.self, from: JSONSerialization.data(withJSONObject: legacy))
        var later = stations[1].coordinate
        later.latitude += 250 / 111_195
        record(&progress, fix(later, time: 150), stations: stations, geometry: geometry)
        XCTAssertFalse(progress.completedStationIds.contains(stations[1].id))
    }
}
