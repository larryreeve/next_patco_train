import CoreLocation
import Foundation

/// Display-only evidence. No route selection, schedule interpolation or arrival side effects.
struct SafetyLocationEstimator {
    static let historyLimit: TimeInterval = 120

    struct Presentation: Equatable {
        let detail: String
        let observedAt: Date
        let historical: Bool
    }

    private struct Observation {
        let fix: CLLocation
        let place: String?
        let travelDirection: String?
        let detail: String?
        let detailUntil: Date
    }

    private struct TrackStop {
        let station: Station
        let along: Double
    }

    private let stations: [Station]
    private let track: [CLLocationCoordinate2D]
    private let stops: [TrackStop]
    private var latest: Date?
    private var observation: Observation?
    private var pendingJump: CLLocation?
    private var continuity = SafetyFixContinuity()
    private var gate = SafetyLocationDisplay()
    private var dwell = StationStopEvidence()
    private var approach: [(along: Double, fix: CLLocation)] = []
    private var interrupted = false

    init(stations: [Station], geometry: PATCOTrackGeometry? = .bundled) {
        self.stations = stations
        guard let west = stations.first(where: { $0.code == "14" }),
              let east = stations.first(where: { $0.code == "1" }),
              let geometry else {
            track = []
            stops = []
            return
        }
        let route = geometry.route(from: west.location, to: east.location)
        track = route
        // Never bridge a missing stop with a false "next stop".
        let projected = stations.compactMap { station -> TrackStop? in
            guard let point = PATCOTrackGeometry.projection(of: station.location, onto: route),
                  point.offset <= LocationThresholds.Station.radius else { return nil }
            return TrackStop(station: station, along: point.along)
        }
        stops = projected.count == stations.count ? projected.sorted { $0.along < $1.along } : []
    }

    mutating func reset() {
        latest = nil
        observation = nil
        pendingJump = nil
        continuity = SafetyFixContinuity()
        gate = SafetyLocationDisplay()
        dwell = StationStopEvidence()
        approach.removeAll()
        interrupted = false
    }

    mutating func observe(_ fix: CLLocation, at now: Date) {
        guard fix.timestamp <= now, fix.timestamp > (latest ?? .distantPast) else { return }
        latest = fix.timestamp
        continuity.observe(fix)
        guard CurrentStationEvidence.isPresenceReading(fix, now: now) else {
            // A weaker fix cannot move the position or renew its original timestamp.
            if let prior = continuity.fallback(after: fix, at: now),
               prior.timestamp == observation?.fix.timestamp, !interrupted { return }
            interrupted = true
            dwell = StationStopEvidence()
            approach.removeAll()
            _ = gate.observe(nil)
            return
        }

        // Reject an implausible one-fix jump even when the reported accuracy
        // is excellent. Show neither conflicting location while reacquiring.
        if let previous = observation?.fix, Self.isJump(from: previous, to: fix),
           pendingJump.map({ Self.isJump(from: $0, to: fix) }) ?? true {
            pendingJump = fix
            interrupted = true
            approach.removeAll()
            dwell = StationStopEvidence()
            continuity = SafetyFixContinuity()
            _ = gate.observe(nil)
            return
        }
        pendingJump = nil
        interrupted = false
        let timestamp = fix.timestamp
        let expires = timestamp.addingTimeInterval(LocationThresholds.Station.maximumAge)
        let velocityKnown = fix.speed.isFinite && fix.speed >= 0 &&
            fix.speedAccuracy.isFinite && fix.speedAccuracy >= 0
        let moving = velocityKnown && fix.speed - fix.speedAccuracy >= 2
        let stopped = velocityKnown && fix.speed + fix.speedAccuracy <= 1
        let station = LocationGuidancePolicy.detectedStation(fix, stations: stations, now: now)
        var place: String?
        var detail: String?
        var travelDirection: String?
        var until = expires

        if let station {
            place = "\(station.name) station area"
            let stable = dwell.accepts(stationId: station.id, station: station.location,
                location: fix, now: now, positionPresence: true)
            if stopped || (!velocityKnown && stable) {
                detail = "At \(station.name) station"
            }
        } else {
            dwell = StationStopEvidence()
        }

        if let point = PATCOTrackGeometry.projection(of: fix, onto: track),
           point.offset + fix.horizontalAccuracy <= 50,
           let left = stops.last(where: { $0.along < point.along }),
           let right = stops.first(where: { $0.along >= point.along }),
           min(point.along - left.along, right.along - point.along) > fix.horizontalAccuracy {
            if place == nil {
                let first = left.station.name.replacingOccurrences(of: " and ", with: " & ")
                let second = right.station.name.replacingOccurrences(of: " and ", with: " & ")
                place = "Between \(first) and \(second)"
            }
            if moving, let eastbound = direction(fix, along: point.along) {
                let next = eastbound ? right : left
                let remaining = abs(next.along - point.along) - fix.horizontalAccuracy
                until = min(expires, timestamp.addingTimeInterval(remaining / (fix.speed + fix.speedAccuracy)))
                let heading = eastbound ? "Eastbound" : "Westbound"
                travelDirection = heading
                detail = "Heading \(heading)\nNext stop: \(next.station.name)"
            }
            if !moving { approach.removeAll() }
        } else {
            approach.removeAll()
        }

        // A position-only reading in the same station may corroborate the
        // previous stop, but cannot extend its motion evidence.
        if detail == nil, !velocityKnown, let station,
           let prior = continuity.fallback(after: fix, at: now),
           prior.speed + prior.speedAccuracy <= 1,
           LocationGuidancePolicy.detectedStation(prior, stations: stations, now: now)?.id == station.id {
            detail = "At \(station.name) station"
            until = prior.timestamp.addingTimeInterval(5)
        }
        let confirmed = gate.observe(detail.map { .init(text: $0, timestamp: timestamp) })
        observation = Observation(fix: fix, place: place,
                                  travelDirection: confirmed != nil && confirmed == detail ? travelDirection : nil,
                                  detail: confirmed,
                                  detailUntil: until)
    }

    func presentation(at now: Date) -> Presentation? {
        guard pendingJump == nil, let observation, let place = observation.place else { return nil }
        let stamp = observation.fix.timestamp
        let age = now.timeIntervalSince(stamp)
        guard (0...Self.historyLimit).contains(age) else { return nil }
        let bridged = latest != stamp
        let passed = observation.fix.speed >= 2 && now >= observation.detailUntil
        let current = !interrupted && !passed && age <= (bridged ? 5 : LocationThresholds.Station.maximumAge)
        if !current {
            let heading = observation.travelDirection.map { "\nLast direction: \($0)" } ?? ""
            return Presentation(detail: place + heading, observedAt: stamp, historical: true)
        }
        let detail = now < observation.detailUntil ? observation.detail : nil
        return Presentation(detail: detail ?? place, observedAt: stamp, historical: false)
    }

    private static func isJump(from prior: CLLocation, to fix: CLLocation) -> Bool {
        let seconds = fix.timestamp.timeIntervalSince(prior.timestamp)
        return seconds <= LocationThresholds.Station.maximumAge &&
            fix.distance(from: prior) > 50 * seconds + prior.horizontalAccuracy + fix.horizontalAccuracy
    }

    private mutating func direction(_ fix: CLLocation, along: Double) -> Bool? {
        // Distance along the bent track, not longitude or the phone's orientation.
        // Require movement beyond BOTH error radii before using it in place of course.
        var trend: Bool?
        approach.removeAll { fix.timestamp.timeIntervalSince($0.fix.timestamp) > 5 }
        defer { approach.append((along, fix)) }
        if let prior = approach.first {
            let seconds = fix.timestamp.timeIntervalSince(prior.fix.timestamp)
            let delta = along - prior.along
            let uncertainty = fix.horizontalAccuracy + prior.fix.horizontalAccuracy
            let maxSpeed = max(fix.speed + fix.speedAccuracy, prior.fix.speed + prior.fix.speedAccuracy)
            if abs(delta) > uncertainty + maxSpeed * seconds {
                approach.removeAll()
                return nil
            }
            if seconds >= 2, abs(delta) > uncertainty + 2 * seconds {
                trend = delta > 0
            }
        }
        guard (0..<360).contains(fix.course), (0...20).contains(fix.courseAccuracy) else { return trend }
        let course = fix.course * .pi / 180
        let ahead = CLLocation(latitude: fix.coordinate.latitude + cos(course) * 40 / 111_195,
            longitude: fix.coordinate.longitude + sin(course) * 40 / (111_195 * cos(fix.coordinate.latitude * .pi / 180)))
        guard let projected = PATCOTrackGeometry.projection(of: ahead, onto: track),
              projected.offset <= 25, abs(projected.along - along) >= 30 else { return nil }
        let eastbound = projected.along > along
        if let trend, trend != eastbound { return nil }
        return eastbound
    }

}
