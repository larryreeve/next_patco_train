#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import XCTest
import Foundation
import CoreLocation

struct UrbanStationArrivalCheck {
    static func run() throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let delayedStations = [
            Station(id: "origin", code: "9", name: "Origin", latitude: 39.99, longitude: -75, zone: "1", url: ""),
            Station(id: "urban", code: "11", name: "Urban", latitude: 40, longitude: -75, zone: "6", url: ""),
            Station(id: "destination", code: "14", name: "Destination", latitude: 40.01, longitude: -75, zone: "6", url: "")
        ]
        var delayed = TripLocationProgress()
        func delayedFix(_ seconds: Double, latitude: Double = 40, accuracy: Double = 1414) {
            let at = base.addingTimeInterval(seconds)
            let reading = CLLocation(coordinate: .init(latitude: latitude, longitude: -75), altitude: 0,
                horizontalAccuracy: accuracy, verticalAccuracy: 1, course: -1,
                speed: accuracy < 50 ? 0 : -1, timestamp: at)
            delayed.observe(reading, stations: delayedStations, geometry: nil, departure: base,
                arrival: base.addingTimeInterval(4000), now: at,
                stationArrivals: ["origin": base, "urban": base.addingTimeInterval(120),
                                  "destination": base.addingTimeInterval(4000)])
        }
        delayedFix(1200, latitude: 39.99, accuracy: 5)
        delayedFix(1320)
        delayedFix(1320)
        XCTAssertNil(delayed.estimatedNearbyStation(stations: delayedStations, now: base.addingTimeInterval(1320)),
                     "Duplicate timestamps cannot establish a tentative station")
        delayedFix(1322)
        XCTAssertEqual(delayed.estimatedNearbyStation(stations: delayedStations, now: base.addingTimeInterval(1322))?.id, "urban")
        XCTAssertFalse(delayed.completedStationIds.contains("urban"), "Near is not passed")
        delayedFix(1323, latitude: 40.0015)
        delayed = try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(delayed))
        delayedFix(1326)
        XCTAssertFalse(delayed.completedStationIds.contains("urban"), "Returning after departure-like drift must restart confirmation")
        delayedFix(1332)
        XCTAssertTrue(delayed.completedStationIds.contains("urban"), "Fresh close readings must recover an unconfirmed intermediate stop")
        XCTAssertFalse(delayed.detectedStationIds.contains("urban"))
        XCTAssertFalse(delayed.completedStationIds.contains("destination"))
        XCTAssertNil(delayed.estimatedNearbyStation(stations: delayedStations, now: base.addingTimeInterval(1357)),
                     "Station estimates expire without fresh supporting evidence")
        let restoredEstimate = try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(delayed))
        XCTAssertEqual(restoredEstimate, delayed)
        // A train dwelling at an accepted underground stop must keep its ETA anchor current.
        for seconds in [1340.0, 1360, 1380] { delayedFix(seconds) }
        XCTAssertEqual(delayed.arrivalAnchorAt, base.addingTimeInterval(1380))
        XCTAssertEqual(delayed.estimatedNearbyStation(stations: delayedStations,
            now: base.addingTimeInterval(1380))?.id, "urban")
        let dwellEstimate = delayed.arrivalEstimate(stations: delayedStations,
            scheduled: ["origin": base, "urban": base.addingTimeInterval(120),
                        "destination": base.addingTimeInterval(4000)], geometry: nil,
            now: base.addingTimeInterval(1380))
        XCTAssertEqual(dwellEstimate?.date, base.addingTimeInterval(5260))
        delayedFix(1380) // Duplicate fixes cannot refresh the estimate.
        delayedFix(1381, latitude: 40.002)
        XCTAssertEqual(delayed.arrivalAnchorAt, base.addingTimeInterval(1380))
        XCTAssertNil(delayed.observedDepartureTimes, "Estimated presence cannot invent departure times")
        XCTAssertNil(delayed.arrivalEstimate(stations: delayedStations,
            scheduled: ["origin": base, "urban": base.addingTimeInterval(120),
                        "destination": base.addingTimeInterval(4000)], geometry: nil,
            now: base.addingTimeInterval(1501)))
        XCTAssertTrue(UrbanStationArrivalPolicy.radius(accuracy: 51) == 100)
        XCTAssertTrue(UrbanStationArrivalPolicy.radius(accuracy: 80) == 120)
        XCTAssertTrue(UrbanStationArrivalPolicy.radius(accuracy: 1414) == 150)
        XCTAssertTrue(!UrbanStationArrivalPolicy.isNearScheduledArrival(base, now: base.addingTimeInterval(-181)))
        XCTAssertTrue(!UrbanStationArrivalPolicy.isNearScheduledArrival(base, now: base.addingTimeInterval(601)))
        func fix(_ seconds: Double, latitude: Double, accuracy: Double, speed: Double = -1) -> CLLocation {
            CLLocation(coordinate: .init(latitude: latitude, longitude: -75), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: 1, course: -1, speed: speed,
                       timestamp: base.addingTimeInterval(seconds))
        }
        // Sparse underground fixes can be closer to the next stop yet still lie
        // within the old 150 m ambiguity margin of the stop just passed.
        for reverse in [false, true] {
            let route = (0..<4).map { index in
                Station(id: "close-\(index)", code: String(11 + index), name: "Close \(index)",
                        latitude: 40 + Double(index) * 0.00225, longitude: -75, zone: "6", url: "")
            }
            let stations = reverse ? Array(route.reversed()) : route
            let direction = reverse ? -1.0 : 1.0
            for scenario in ["next", "old anchor", "destination", "future competitor", "midpoint", "fast", "duplicate", "no anchor"] {
                var progress = TripLocationProgress()
                let target = scenario == "destination" ? 3 : 1
                func observe(_ index: Int, _ seconds: Double, offset: Double = 0,
                             accuracy: Double = 900, speed: Double = -1) {
                    let reading = fix(seconds, latitude: stations[index].latitude + direction * offset,
                                      accuracy: accuracy, speed: speed)
                    progress.observe(reading, stations: stations, geometry: nil, departure: base,
                        arrival: base.addingTimeInterval(1000), now: reading.timestamp,
                        stationArrivals: Dictionary(uniqueKeysWithValues: stations.enumerated().map {
                            ($0.element.id, base.addingTimeInterval(Double($0.offset) * 100))
                        }))
                }
                if scenario != "no anchor" { observe(target - 1, 1, accuracy: 5, speed: 0) }
                let start = scenario == "old anchor" ? 200.0 : 100.0
                let offset = scenario == "future competitor" ? 0.00072
                    : scenario == "midpoint" ? -0.0011 : -0.00072
                observe(target, start, offset: offset, speed: scenario == "fast" ? 10 : -1)
                progress = try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(progress))
                observe(target, scenario == "duplicate" ? start : start + 6,
                        offset: offset, speed: scenario == "fast" ? 10 : -1)
                XCTAssertEqual(progress.completedStationIds.contains(stations[target].id), scenario == "next",
                               "Route ambiguity: \(scenario), reverse \(reverse)")
                XCTAssertFalse(progress.detectedStationIds.contains(stations[target].id))
                XCTAssertFalse(progress.completedStationIds.contains(stations.last!.id))
            }
            for scenario in ["brief ambiguity", "conflicting station", "expired gap"] {
                var progress = TripLocationProgress()
                func observe(_ index: Int, _ seconds: Double, offset: Double = 0, accuracy: Double = 900) {
                    let reading = fix(seconds, latitude: stations[index].latitude + direction * offset,
                                      accuracy: accuracy, speed: accuracy < 50 ? 0 : -1)
                    progress.observe(reading, stations: stations, geometry: nil, departure: base,
                        arrival: base.addingTimeInterval(1000), now: reading.timestamp,
                        stationArrivals: Dictionary(uniqueKeysWithValues: stations.map { ($0.id, base) }))
                }
                observe(0, 1, accuracy: 5)
                observe(1, 200)
                observe(scenario == "conflicting station" ? 2 : 1, 202, offset: -0.00072)
                XCTAssertNil(progress.estimatedNearbyStation(stations: stations, now: base.addingTimeInterval(202)),
                             "Ambiguous readings must not add a confirmation vote")
                XCTAssertEqual(progress.arrivalAnchorStationId, stations[0].id)
                progress = try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(progress))
                observe(1, scenario == "expired gap" ? 261 : 206)
                XCTAssertFalse(progress.completedStationIds.contains(stations[1].id),
                               "Evidence retention: \(scenario), reverse \(reverse)")
                if scenario == "brief ambiguity" {
                    observe(1, 212)
                    XCTAssertTrue(progress.completedStationIds.contains(stations[1].id))
                }
            }
        }
        for reverse in [false, true] {
            let route = (0..<4).map { index in
                Station(id: "sequence-\(index)", code: String(11 + index), name: "Stop \(index)",
                        latitude: 40 + Double(index) * 0.005, longitude: -75, zone: "6", url: "")
            }
            let stations = reverse ? Array(route.reversed()) : route
            for scenario in ["valid", "expired", "duplicate", "fast", "inaccurate", "outside", "unestablished", "backward"] {
                var progress = TripLocationProgress()
                func observe(_ index: Int, _ seconds: Double, accuracy: Double = 1414,
                             speed: Double = -1, offset: Double = 0) {
                    let reading = fix(seconds, latitude: stations[index].latitude + offset,
                                      accuracy: accuracy, speed: speed)
                    progress.observe(reading, stations: stations, geometry: nil, departure: base,
                        arrival: base.addingTimeInterval(1000), now: reading.timestamp,
                        stationArrivals: Dictionary(uniqueKeysWithValues: stations.map { ($0.id, base.addingTimeInterval(100)) }))
                }
                if scenario != "unestablished" { observe(0, 1, accuracy: 5, speed: 0) }
                observe(1, 100)
                progress = try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(progress))
                if scenario == "backward" { observe(0, 110) }
                observe(2, scenario == "expired" ? 281 : scenario == "duplicate" ? 100 : 150,
                        accuracy: scenario == "inaccurate" ? 2400 : 1414,
                        speed: scenario == "fast" ? 10 : -1,
                        offset: scenario == "outside" ? 0.002 : 0)
                XCTAssertEqual(progress.completedStationIds.contains(stations[1].id), scenario == "valid", scenario)
                XCTAssertFalse(progress.completedStationIds.contains(stations[2].id))
                XCTAssertFalse(progress.detectedStationIds.contains(stations[1].id))
                XCTAssertNil(progress.observedDepartureTimes)
                if scenario == "valid" {
                    observe(3, 176)
                    XCTAssertTrue(progress.completedStationIds.contains(stations[2].id))
                    XCTAssertFalse(progress.completedStationIds.contains(stations[3].id), "A single destination fix must never confirm arrival")
                    XCTAssertEqual(progress.arrivalAnchorStationId, stations[0].id, "Backfill cannot invent an ETA anchor")
                }
            }
        }
        for code in ["8", "9", "10", "11", "12", "13", "14"] {
            let stations = [Station(id: "2", code: "2", name: "Origin", latitude: 39.99, longitude: -75, zone: "1", url: ""),
                            Station(id: code, code: code, name: "Urban", latitude: 40, longitude: -75, zone: "6", url: ""),
                            Station(id: "end", code: "1", name: "Destination", latitude: 40.01, longitude: -75, zone: "1", url: "")]
            for scenario in ["valid", "future", "fast", "outside", "no timing", "no progress", "duplicate", "too soon", "gap", "two readings"] {
                var progress = TripLocationProgress()
                let skipped = Station(id: "skipped", code: "3", name: "Skipped", latitude: 39.995,
                                      longitude: -75, zone: "1", url: "")
                let ordered = [stations[0], skipped] + Array(stations.dropFirst())
                func observe(_ reading: CLLocation) {
                    progress.observe(reading, stations: ordered, geometry: nil, departure: base,
                        arrival: base.addingTimeInterval(1000), now: reading.timestamp,
                        stationArrivals: scenario == "no timing" ? [:] : [code: base.addingTimeInterval(scenario == "future" ? 600 : 100)])
                }
                if scenario != "no progress" { observe(fix(1, latitude: 39.99, accuracy: 10, speed: 0)) }
                let latitude = scenario == "outside" ? 40.002 : 40.0003
                let speed = scenario == "fast" ? 10.0 : -1.0
                observe(fix(100, latitude: latitude, accuracy: 1414, speed: speed))
                XCTAssertTrue(!progress.detectedStationIds.contains(code))
                if scenario != "two readings" {
                    observe(fix(scenario == "duplicate" ? 100 : 102, latitude: latitude, accuracy: 1414, speed: speed))
                }
                XCTAssertTrue(progress.inferredStationIds?.contains(code) != true, "Must wait for distinct fixes spanning at least five seconds")
                progress = try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(progress))
                let finalTime = scenario == "duplicate" ? 100.0 : scenario == "too soon" ? 104 : scenario == "gap" ? 163 : 105
                observe(fix(finalTime, latitude: latitude, accuracy: 1414, speed: speed))
                XCTAssertTrue(!progress.detectedStationIds.contains(code))
                XCTAssertTrue((progress.inferredStationIds?.contains(code) == true) == (scenario == "valid" || scenario == "two readings"), "\(code): \(scenario)")
                XCTAssertEqual(progress.completedStationIds.contains(skipped.id),
                               scenario == "valid" || scenario == "two readings")
                XCTAssertFalse(progress.detectedStationIds.contains(skipped.id))
                XCTAssertTrue(progress.latitude == nil, "Poor fixes must not move the train marker")
            }
            var destinationProgress = TripLocationProgress()
            for seconds in [1.0, 100.0, 102.0, 105.0, 109.0, 110.0] {
                let reading = seconds == 1 ? fix(seconds, latitude: 39.99, accuracy: 10, speed: 0)
                    : fix(seconds, latitude: 40.0003, accuracy: 1414)
                destinationProgress.observe(reading, stations: Array(stations.prefix(2)), geometry: nil,
                    departure: base, arrival: base.addingTimeInterval(1000), now: reading.timestamp,
                    stationArrivals: [code: base.addingTimeInterval(100)])
                XCTAssertTrue((destinationProgress.inferredStationIds?.contains(code) == true) == (seconds == 110),
                             "The destination stop must retain the longer ten-second window")
            }
        }
        for reversed in [false, true] {
            let stations = reversed ? Array(delayedStations.reversed()) : delayedStations
            for scenario in ["origin", "intermediate", "destination", "duplicate", "short", "gap",
                             "fast", "outside", "no timing", "future", "stale", "ambiguous"] {
                var progress = TripLocationProgress()
                let index = scenario == "origin" ? 0 : scenario == "destination" ? 2 : 1
                let station = stations[index]
                var ordered = stations
                if scenario == "ambiguous" {
                    ordered.insert(Station(id: "close", code: "12", name: "Close", latitude: station.latitude + 0.0005,
                                           longitude: -75, zone: "6", url: ""), at: index + 1)
                }
                let times: [Double] = scenario == "duplicate" ? [100, 100, 100]
                    : scenario == "short" ? [100, 105, 114]
                    : scenario == "gap" ? [100, 111, 160] : [100, 111, 116]
                for (readingIndex, seconds) in times.enumerated() {
                    let reading = fix(seconds, latitude: station.latitude + (scenario == "outside" ? 0.002 : 0),
                                      accuracy: 1414, speed: scenario == "fast" ? 10 : -1)
                    progress.observe(reading, stations: ordered, geometry: nil, departure: base,
                        arrival: base.addingTimeInterval(1000),
                        now: reading.timestamp.addingTimeInterval(scenario == "stale" ? 16 : 0),
                        stationArrivals: scenario == "no timing" ? [:]
                            : [station.id: base.addingTimeInterval(scenario == "future" ? 600 : 100)])
                    if readingIndex < 2 { XCTAssertTrue(progress.completedStationIds.isEmpty) }
                    progress = try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(progress))
                }
                let accepted = scenario == "origin" || scenario == "intermediate"
                XCTAssertEqual(progress.completedStationIds.contains(station.id), accepted, "Bootstrap: \(scenario), reverse \(reversed)")
                XCTAssertTrue(progress.detectedStationIds.isEmpty, "Bootstrap never claims precise detection")
                XCTAssertNil(progress.positionAt, "Bootstrap never creates a GPS position")
                XCTAssertFalse(progress.completedStationIds.contains(stations.last!.id), "Cannot bootstrap destination arrival")
                if scenario == "intermediate" {
                    XCTAssertTrue(progress.completedStationIds.contains(stations[0].id), "Backfill earlier stops in route order")
                }
            }
        }
        for offset in [0.0, 1000.0, -1000.0] {
            var gate = DestinationArrivalGate()
            let origin = CLLocation(latitude: 39.9, longitude: -75)
            let destination = CLLocation(latitude: 40, longitude: -75)
            for reading in [fix(1, latitude: 39.91, accuracy: 10), fix(60, latitude: 39.98, accuracy: 10)] {
                gate.observeJourney(origin: origin, destination: destination, location: reading,
                                    selectedAt: base, now: reading.timestamp)
            }
            gate.expectedArrival = base.addingTimeInterval(130 + offset)
            for seconds in [100.0, 105.0, 109.0, 110.0] {
                let reading = fix(seconds, latitude: 40.0003, accuracy: 1414)
                let accepted = gate.accepts(destinationId: "11", station: destination, location: reading,
                    nearestOtherStationDistance: 500, routeSelectedAt: base, now: reading.timestamp,
                    undergroundDestination: true)
                XCTAssertTrue(accepted == (seconds == 110 && offset == 0), "Destination schedule window and ten-second confirmation")
            }
        }
        let tunnel = (0..<4).map { index in
            Station(id: "t\(index)", code: "\(11 + index)", name: "Tunnel \(index)",
                    latitude: 40 + Double(index) * 0.01, longitude: -75, zone: "6", url: "")
        }
        let timetable = Dictionary(uniqueKeysWithValues: tunnel.enumerated().map {
            ($0.element.id, base.addingTimeInterval(Double($0.offset) * 120))
        })
        var tunnelProgress = TripLocationProgress()
        let anchor = CLLocation(coordinate: tunnel[1].coordinate, altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: 0,
            timestamp: base.addingTimeInterval(360))
        tunnelProgress.observe(anchor, stations: tunnel, geometry: nil, departure: base,
            arrival: base.addingTimeInterval(1000), now: anchor.timestamp)
        let before = tunnelProgress
        let projected = tunnelProgress.undergroundProjection(stations: tunnel, scheduled: timetable,
            now: base.addingTimeInterval(520))
        XCTAssertEqual(projected?.station.id, tunnel[2].id)
        XCTAssertEqual(projected?.passedStationIds, [tunnel[2].id])
        XCTAssertEqual(projected?.arrival.date, base.addingTimeInterval(600), "Carry four minutes of observed delay")
        XCTAssertEqual(tunnelProgress, before, "Clock progression must not mutate arrival evidence")
        var surfaceRoute = tunnel
        surfaceRoute[2] = Station(id: tunnel[2].id, code: "2", name: "Surface",
            latitude: tunnel[2].latitude, longitude: -75, zone: "1", url: "")
        XCTAssertNil(tunnelProgress.undergroundProjection(stations: surfaceRoute, scheduled: timetable,
            now: base.addingTimeInterval(520)), "Do not extrapolate across surface stations")
        XCTAssertNil(tunnelProgress.undergroundProjection(stations: tunnel, scheduled: [:],
            now: base.addingTimeInterval(520)))
        var atOrigin = TripLocationProgress()
        let originFix = CLLocation(coordinate: tunnel[0].coordinate, altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: 0, timestamp: base)
        atOrigin.observe(originFix, stations: tunnel, geometry: nil, departure: base,
            arrival: base.addingTimeInterval(1000), now: base)
        XCTAssertNil(atOrigin.undergroundProjection(stations: tunnel, scheduled: timetable,
            now: base.addingTimeInterval(240)), "Waiting at the origin is not boarding evidence")
        let destinationProjection = tunnelProgress.undergroundProjection(stations: tunnel, scheduled: timetable,
            now: base.addingTimeInterval(650))
        XCTAssertEqual(destinationProjection?.station.id, tunnel[3].id)
        XCTAssertFalse(destinationProjection!.passedStationIds.contains(tunnel[3].id))
        XCTAssertNil(tunnelProgress.undergroundProjection(stations: tunnel, scheduled: timetable,
            now: base.addingTimeInterval(961)), "Never extend the signal-loss window on redraw")
        XCTAssertNil(TripLocationProgress().undergroundProjection(stations: tunnel, scheduled: timetable,
            now: base.addingTimeInterval(520)), "A timetable alone cannot establish journey progress")
        let restored = try JSONDecoder().decode(TripLocationProgress.self, from: JSONEncoder().encode(tunnelProgress))
        XCTAssertEqual(restored.undergroundProjection(stations: tunnel, scheduled: timetable,
            now: base.addingTimeInterval(520))?.arrival.date, projected?.arrival.date)
        let recovered = CLLocation(coordinate: tunnel[2].coordinate, altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: 0,
            timestamp: base.addingTimeInterval(550))
        tunnelProgress.observe(recovered, stations: tunnel, geometry: nil, departure: base,
            arrival: base.addingTimeInterval(1000), now: recovered.timestamp)
        XCTAssertNil(tunnelProgress.undergroundProjection(stations: tunnel, scheduled: timetable,
            now: recovered.timestamp), "Fresh station evidence supersedes extrapolation")
        print("Urban station arrival checks passed")
    }
}
