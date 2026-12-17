import Combine
import CoreLocation
import Foundation
import Darwin

enum TripArrivalEstimatePolicy {
    static let gpsMaximumAge: TimeInterval = 15
    static let stationAnchorMaximumAge: TimeInterval = 120
    static let maximumTrackOffsetMeters = 150.0
}

enum TripSpeedPresentation {
    static func isBeyondOrigin(_ location: CLLocation, origin: CLLocation,
                               destination: CLLocation, geometry: PATCOTrackGeometry) -> Bool {
        guard location.horizontalAccuracy.isFinite, location.horizontalAccuracy >= 0 else { return false }
        let route = geometry.route(from: origin, to: destination)
        guard let position = PATCOTrackGeometry.projection(of: location, onto: route),
              let start = PATCOTrackGeometry.projection(of: origin, onto: route),
              position.offset + location.horizontalAccuracy <= 100,
              start.offset <= 150 else { return false }
        return position.along - start.along - location.horizontalAccuracy > LocationGuidancePolicy.stationRadiusMeters
    }

    static func label(milesPerHour: Int) -> String {
        milesPerHour <= 1 ? "Stopped" : "\(milesPerHour) mph"
    }

    static func isDuringTrip(departure: Date, arrival: Date, now: Date) -> Bool {
        now >= departure && now < arrival
    }

    static func milesPerHour(_ location: CLLocation?, now: Date = Date()) -> Int? {
        guard let location,
              (0...10).contains(now.timeIntervalSince(location.timestamp)),
              CLLocationCoordinate2DIsValid(location.coordinate),
              location.horizontalAccuracy.isFinite,
              location.horizontalAccuracy > 0, location.horizontalAccuracy <= LocationThresholds.Station.maximumAccuracy,
              location.speed.isFinite, location.speed >= 0,
              location.speedAccuracy.isFinite,
              location.speedAccuracy >= 0, location.speedAccuracy <= 5,
              location.speed < 100 else { return nil }
        return Int((location.speed * 2.2369362921).rounded())
    }
}

struct PATCOTrackGeometry: Decodable {
    let shapes: [[[Double]]]

    static let bundled: PATCOTrackGeometry? = {
        guard let url = Bundle.main.url(forResource: "patco_tracks", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()

    func route(from origin: CLLocation, to destination: CLLocation) -> [CLLocationCoordinate2D] {
        var best: [CLLocationCoordinate2D] = []
        var bestDistance = Double.infinity
        for shape in shapes {
            let points = shape.compactMap { point -> CLLocation? in
                guard point.count == 2 else { return nil }
                let value = CLLocation(latitude: point[0], longitude: point[1])
                return CLLocationCoordinate2DIsValid(value.coordinate) ? value : nil
            }
            guard let start = points.indices.min(by: { points[$0].distance(from: origin) < points[$1].distance(from: origin) }),
                  let end = points.indices.min(by: { points[$0].distance(from: destination) < points[$1].distance(from: destination) }), start != end else { continue }
            let distance = points[start].distance(from: origin) + points[end].distance(from: destination)
            guard distance < bestDistance else { continue }
            bestDistance = distance
            let segment = Array(points[min(start, end)...max(start, end)])
            best = (start < end ? segment : Array(segment.reversed())).map(\.coordinate)
        }
        return bestDistance <= 600 ? best : []
    }

    static func projection(of location: CLLocation, onto route: [CLLocationCoordinate2D]) -> (along: Double, offset: Double)? {
        let scale = 6_371_000.0 * Double.pi / 180
        let longitudeScale = scale * cos(location.coordinate.latitude * Double.pi / 180)
        var traversed = 0.0
        var best: (along: Double, offset: Double)?
        for (a, b) in zip(route, route.dropFirst()) {
            let ax = (a.longitude - location.coordinate.longitude) * longitudeScale
            let ay = (a.latitude - location.coordinate.latitude) * scale
            let dx = (b.longitude - a.longitude) * longitudeScale
            let dy = (b.latitude - a.latitude) * scale
            let lengthSquared = dx * dx + dy * dy
            let length = CLLocation(latitude: a.latitude, longitude: a.longitude)
                .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
            let t = lengthSquared > 0 ? min(1, max(0, -(ax * dx + ay * dy) / lengthSquared)) : 0
            let offset = hypot(ax + t * dx, ay + t * dy)
            if best.map({ offset < $0.offset }) ?? true { best = (traversed + t * length, offset) }
            traversed += length
        }
        return best
    }

    func isNearTrack(_ location: CLLocation) -> Bool {
        guard CLLocationCoordinate2DIsValid(location.coordinate),
              location.horizontalAccuracy.isFinite,
              location.horizontalAccuracy > 0, location.horizontalAccuracy <= 50 else { return false }
        // Local projection is sufficient for this short rail line. Clamp to actual segments,
        // not extended station-to-station lines; include uncertainty in the 100 m corridor.
        let latitudeScale = 6_371_000.0 * Double.pi / 180
        let longitudeScale = latitudeScale * cos(location.coordinate.latitude * Double.pi / 180)
        for shape in shapes {
            for (a, b) in zip(shape, shape.dropFirst()) {
                guard a.count == 2, b.count == 2,
                      CLLocationCoordinate2DIsValid(.init(latitude: a[0], longitude: a[1])),
                      CLLocationCoordinate2DIsValid(.init(latitude: b[0], longitude: b[1])) else { continue }
                let ax = (a[1] - location.coordinate.longitude) * longitudeScale
                let ay = (a[0] - location.coordinate.latitude) * latitudeScale
                let dx = (b[1] - a[1]) * longitudeScale
                let dy = (b[0] - a[0]) * latitudeScale
                let lengthSquared = dx * dx + dy * dy
                let t = lengthSquared > 0 ? min(1, max(0, -(ax * dx + ay * dy) / lengthSquared)) : 0
                if hypot(ax + t * dx, ay + t * dy) + location.horizontalAccuracy <= 100 { return true }
            }
        }
        return false
    }
}

enum TripMapFocus {
    static func stationIndices(stations: [Station], completedIds: Set<String>,
                               position: CLLocationCoordinate2D?) -> [Int] {
        guard !stations.isEmpty else { return [] }
        let passed = stations.lastIndex { completedIds.contains($0.id) } ?? 0
        let nearest = position.flatMap { coordinate -> Int? in
            guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            return stations.indices.min { location.distance(from: stations[$0].location) < location.distance(from: stations[$1].location) }
        } ?? passed
        let anchor = max(passed, nearest)
        return Array(max(0, anchor - 1)...min(stations.count - 1, anchor + 1))
    }
}

struct TripLocationProgress: Codable, Equatable, @unchecked Sendable {
    var detectedStationIds: Set<String> = []
    private(set) var inferredStationIds: Set<String>?
    private(set) var observedDepartureTimes: [String: Date]?
    private var departureCandidateId: String?
    private var departureCandidateAt: Date?
    var completedStationIds: Set<String> { detectedStationIds.union(inferredStationIds ?? []) }

    func completedStationIds(along stations: [Station]) -> Set<String> {
        guard let furthest = stations.lastIndex(where: { completedStationIds.contains($0.id) }) else {
            return completedStationIds
        }
        return completedStationIds.union(stations[...furthest].map(\.id))
    }
    var lastStationIndex = -1
    var latitude: Double?
    var longitude: Double?
    var positionAt: Date?
    private(set) var arrivalAnchorStationId: Station.ID?
    private(set) var arrivalAnchorAt: Date?
    private var lastReadingAt: Date?
    private var urbanCandidateId: Station.ID?
    private var urbanFirstAt: Date?
    private var urbanLastAt: Date?
    private var urbanReadingCount: Int?
    private var urbanLatitude: Double?
    private var urbanLongitude: Double?
    private var departedUrbanStationId: Station.ID?
    private var sequenceCandidateId: Station.ID?
    private var sequenceCandidateAt: Date?
    private struct PassageSample: Codable, Equatable {
        let routeIDs: [String]
        let along: Double
        let at: Date
    }
    private var passageSample: PassageSample?
    var undergroundPassageEvidenceAt: Date? { passageSample?.at }
    struct DiagnosticState: Codable, Equatable {
        let lastReadingAt: Date?
        let lastStationIndex: Int
        let detectedStationIDs: [String]
        let inferredStationIDs: [String]
        let arrivalAnchorStationID: String?
        let arrivalAnchorAt: Date?
        let candidateStationID: String?
        let candidateFirstAt: Date?
        let candidateLastAt: Date?
        let candidateReadingCount: Int?
        let candidateLatitude: Double?
        let candidateLongitude: Double?
        let sequenceCandidateStationID: String?
        let sequenceCandidateAt: Date?
        let observedDepartureTimes: [String: Date]
        let passageAlongMeters: Double?
        let passageAt: Date?
        let decisionDetail: String?
    }

    var diagnosticState: DiagnosticState {
        .init(lastReadingAt: lastReadingAt, lastStationIndex: lastStationIndex,
              detectedStationIDs: detectedStationIds.sorted(), inferredStationIDs: (inferredStationIds ?? []).sorted(),
              arrivalAnchorStationID: arrivalAnchorStationId, arrivalAnchorAt: arrivalAnchorAt,
              candidateStationID: urbanCandidateId, candidateFirstAt: urbanFirstAt,
              candidateLastAt: urbanLastAt, candidateReadingCount: urbanReadingCount,
              candidateLatitude: urbanLatitude, candidateLongitude: urbanLongitude,
              sequenceCandidateStationID: sequenceCandidateId, sequenceCandidateAt: sequenceCandidateAt,
              observedDepartureTimes: observedDepartureTimes ?? [:],
              passageAlongMeters: passageSample?.along, passageAt: passageSample?.at,
              decisionDetail: undergroundStatus)
    }
    private(set) var undergroundStatus: String?

    func estimatedNearbyStation(stations: [Station], now: Date) -> Station? {
        guard let id = urbanCandidateId, let at = urbanLastAt,
              id != departedUrbanStationId,
              lastReadingAt == at,
              (urbanReadingCount ?? 0) >= 2,
              (0...15).contains(now.timeIntervalSince(at)) else { return nil }
        return stations.first { $0.id == id }
    }

    private func expectedArrival(at id: Station.ID, scheduled: [Station.ID: Date], now: Date) -> Date? {
        guard let planned = scheduled[id] else { return nil }
        guard let anchor = arrivalAnchorStationId, let observed = arrivalAnchorAt,
              let anchorSchedule = scheduled[anchor],
              (0...600).contains(now.timeIntervalSince(observed)) else { return planned }
        return planned.addingTimeInterval(observed.timeIntervalSince(anchorSchedule))
    }

    private mutating func resetUndergroundCandidate() {
        urbanCandidateId = nil
        urbanFirstAt = nil
        urbanLastAt = nil
        urbanReadingCount = nil
        urbanLatitude = nil
        urbanLongitude = nil
    }

    struct MapPosition {
        let coordinate: CLLocationCoordinate2D
        let title: String
        let isFreshGPS: Bool
    }

    struct ArrivalEstimate {
        let date: Date
        let basis: String
        let observedAt: Date

        func arrival(at scheduledStop: Date, scheduledDestination: Date, now: Date) -> Date? {
            guard scheduledStop <= scheduledDestination else { return nil }
            let estimate = scheduledStop.addingTimeInterval(date.timeIntervalSince(scheduledDestination))
            return estimate >= now ? estimate : nil
        }

        func delayMinutes(scheduled: Date) -> Int {
            // Compare the displayed minutes, not a separately rounded seconds-level delay.
            Int(floor(date.timeIntervalSince1970 / 60)
                - floor(scheduled.timeIntervalSince1970 / 60))
        }

        func delayText(scheduled: Date) -> String {
            let minutes = delayMinutes(scheduled: scheduled)
            if minutes == 0 { return "On time" }
            return minutes > 0 ? "\(minutes) min late" : "\(-minutes) min early"
        }
    }

    struct UndergroundProjection {
        let station: Station
        let passedStationIds: Set<String>
        let arrival: ArrivalEstimate
    }

    /// Presentation-only dead reckoning. Never writes detection or arrival evidence.
    func undergroundProjection(stations: [Station], scheduled: [Station.ID: Date],
                               now: Date) -> UndergroundProjection? {
        guard let anchorID = arrivalAnchorStationId, let anchorAt = arrivalAnchorAt,
              let index = stations.firstIndex(where: { $0.id == anchorID }),
              let planned = scheduled[anchorID], let destination = stations.last,
              let end = scheduled[destination.id],
              !completedStationIds.contains(destination.id),
              (30...600).contains(now.timeIntervalSince(anchorAt)),
              positionAt.map({ now.timeIntervalSince($0) > 15 }) ?? true,
              index > 0 || observedDepartureTimes?[anchorID] != nil else { return nil }
        let observed = observedDepartureTimes?[anchorID] ?? anchorAt
        let delay = observed.timeIntervalSince(planned)
        var passed = Set<String>()
        var current: Station?
        // Do not extrapolate through above-ground stops or beyond this route.
        for station in stations.dropFirst(index + 1) {
            guard station.supportsUndergroundReturnRecovery, let time = scheduled[station.id] else { break }
            let expected = time.addingTimeInterval(delay)
            guard now >= expected.addingTimeInterval(-60) else { break }
            current = station
            if now >= expected.addingTimeInterval(30), station.id != destination.id {
                passed.insert(station.id)
            }
        }
        guard let current, end.addingTimeInterval(delay + 120) >= now else { return nil }
        return UndergroundProjection(station: current, passedStationIds: passed,
            arrival: ArrivalEstimate(date: end.addingTimeInterval(delay),
                basis: "Underground estimate from \(stations[index].name); signal unavailable",
                observedAt: observed))
    }

    func arrivalEstimate(stations: [Station], scheduled: [Station.ID: Date],
                         geometry: PATCOTrackGeometry?, now: Date = Date()) -> ArrivalEstimate? {
        guard let first = stations.first, let last = stations.last, stations.count >= 2,
              let start = scheduled[first.id], let end = scheduled[last.id], now >= start,
              end > start, !completedStationIds.contains(last.id) else { return nil }
        if let position = mapPosition(stations: stations, geometry: geometry, now: now), position.isFreshGPS,
           let observedAt = positionAt, observedAt >= start, let geometry {
            let route = geometry.route(from: first.location, to: last.location)
            let location = CLLocation(latitude: position.coordinate.latitude, longitude: position.coordinate.longitude)
            if let projected = PATCOTrackGeometry.projection(of: location, onto: route), projected.offset <= TripArrivalEstimatePolicy.maximumTrackOffsetMeters {
                for (left, right) in zip(stations, stations.dropFirst()) {
                    guard let a = PATCOTrackGeometry.projection(of: left.location, onto: route),
                          let b = PATCOTrackGeometry.projection(of: right.location, onto: route),
                          b.along > a.along, projected.along >= a.along, projected.along <= b.along,
                          let from = scheduled[left.id], let to = scheduled[right.id], to > from else { continue }
                    let fraction = (projected.along - a.along) / (b.along - a.along)
                    let scheduledPosition = from.addingTimeInterval(to.timeIntervalSince(from) * fraction)
                    let estimate = end.addingTimeInterval(observedAt.timeIntervalSince(scheduledPosition))
                    if estimate >= now {
                        return ArrivalEstimate(date: estimate, basis: "Based on current location", observedAt: observedAt)
                    }
                }
            }
        }
        // Only directly observed stations have an anchor; backfilled passed stops do not.
        guard let id = arrivalAnchorStationId, let observedAt = arrivalAnchorAt, observedAt >= start,
              (0...TripArrivalEstimatePolicy.stationAnchorMaximumAge).contains(now.timeIntervalSince(observedAt)),
              let station = stations.first(where: { $0.id == id }), let planned = scheduled[id] else { return nil }
        let estimate = end.addingTimeInterval(observedAt.timeIntervalSince(planned))
        guard estimate >= now else { return nil }
        return ArrivalEstimate(date: estimate,
            basis: "Based on \(station.name)\(detectedStationIds.contains(id) ? "" : " (estimated)")", observedAt: observedAt)
    }

    func mapPosition(stations: [Station], geometry: PATCOTrackGeometry?, now: Date = Date()) -> MapPosition? {
        if let station = estimatedNearbyStation(stations: stations, now: now) {
            return MapPosition(coordinate: station.coordinate,
                               title: "Near \(station.name) · estimated", isFreshGPS: false)
        }
        let gps: CLLocation? = latitude.flatMap { latitude in
            longitude.map { CLLocation(latitude: latitude, longitude: $0) }
        }
        let completed = stations.last { completedStationIds.contains($0.id) }
        if let completed {
            let track = stations.first.flatMap { first in
                stations.last.flatMap { last in geometry?.route(from: first.location, to: last.location) }
            } ?? []
            let route = track.count > 1 ? track : stations.map(\.coordinate)
            let gpsAlong = gps.flatMap { PATCOTrackGeometry.projection(of: $0, onto: route)?.along }
            let stationAlong = PATCOTrackGeometry.projection(of: completed.location, onto: route)?.along
            let gpsAtOrBeyondStation = gpsAlong.flatMap { position in stationAlong.map { position >= $0 } } ?? false
            if positionAt == nil || !gpsAtOrBeyondStation {
                return MapPosition(coordinate: completed.coordinate,
                    title: detectedStationIds.contains(completed.id) ? "Last confirmed station" : "Estimated station position",
                    isFreshGPS: false)
            }
        }
        guard let gps, let positionAt else { return nil }
        let fresh = (0...TripArrivalEstimatePolicy.gpsMaximumAge).contains(now.timeIntervalSince(positionAt))
        return MapPosition(coordinate: gps.coordinate,
                           title: fresh ? "Estimated train position" : "Last known position", isFreshGPS: fresh)
    }

    mutating func observe(_ location: CLLocation, stations: [Station], geometry: PATCOTrackGeometry?,
                          departure: Date, arrival: Date, now: Date = Date(),
                          stationArrivals: [Station.ID: Date] = [:]) {
        // An accepted later stop implies passage through all earlier stops in trip order.
        // Keep inferred passage separate from direct station detection.
        defer {
            let inferred = completedStationIds(along: stations).subtracting(detectedStationIds)
            if !inferred.isEmpty { inferredStationIds = inferred }
        }
        guard now >= departure, now < ScheduledTripExpiration.deadline(arrivalDate: arrival),
              CLLocationCoordinate2DIsValid(location.coordinate),
              location.timestamp >= departure,
              lastReadingAt.map({ location.timestamp > $0 }) ?? true else { return }
        if !CurrentStationEvidence.isPresenceReading(location, now: now) {
            // Coarse fixes can identify a station estimate, never a precise train position.
            guard (0...15).contains(now.timeIntervalSince(location.timestamp)),
                  location.horizontalAccuracy.isFinite, LocationThresholds.Underground.arrivalAccuracyRange.contains(location.horizontalAccuracy) else {
                passageSample = nil
                resetUndergroundCandidate()
                undergroundStatus = "Reading stale or accuracy outside underground range"
                return
            }
            lastReadingAt = location.timestamp
            defer {
                if let passage = observeUndergroundPassage(location, stations: stations,
                    geometry: geometry, scheduled: stationArrivals, now: now) {
                    undergroundStatus = "\(undergroundStatus ?? ""); \(passage)"
                }
            }
            let ranked = stations.enumerated().sorted {
                location.distance(from: $0.element.location) < location.distance(from: $1.element.location)
            }
            guard let nearest = ranked.first else { return }
            let distance = location.distance(from: nearest.element.location)
            if departedUrbanStationId != nearest.element.id { departedUrbanStationId = nil }
            // Reacquire an unconfirmed intermediate stop after coarse GPS drift.
            // Never resurrect accepted presence or weaken destination confirmation.
            if departedUrbanStationId == nearest.element.id,
               nearest.offset > lastStationIndex, nearest.offset < stations.count - 1,
               distance <= 75, location.speed.isFinite, location.speed <= 2 {
                departedUrbanStationId = nil
                resetUndergroundCandidate()
            }
            if urbanCandidateId == nearest.element.id {
                let previousDistance = urbanLatitude.flatMap { latitude in
                    urbanLongitude.map {
                        CLLocation(latitude: latitude, longitude: $0).distance(from: nearest.element.location)
                    }
                }
                if UndergroundStationPresence.isDeparting(location, distance: distance,
                                                          previousDistance: previousDistance) {
                    departedUrbanStationId = nearest.element.id
                }
            }
            let separation = ranked.dropFirst().first.map { location.distance(from: $0.element.location) - distance } ?? .infinity
            let expected = expectedArrival(at: nearest.element.id, scheduled: stationArrivals, now: now)
            let isDestination = nearest.offset == stations.count - 1
            let isEstablishingProgress = lastStationIndex < 0
            // Route order can resolve competition behind a candidate, never ahead
            // of it or at the destination. Skipped stops require repeated evidence.
            let forwardSeparation = ranked.dropFirst().filter { $0.offset > lastStationIndex }
                .map { location.distance(from: $0.element.location) - distance }.min() ?? .infinity
            let hasRecentAnchor = arrivalAnchorAt.map {
                (0...180).contains(location.timestamp.timeIntervalSince($0))
            } ?? false
            let sequenceResolvesAmbiguity = !isDestination && !isEstablishingProgress
                && nearest.offset == lastStationIndex + 1 && hasRecentAnchor
                && separation >= 75 && forwardSeparation >= 150
            let separationFromLaterStops = ranked.dropFirst().filter { $0.offset > nearest.offset }
                .map { location.distance(from: $0.element.location) - distance }.min() ?? .infinity
            let skippedStops = nearest.offset - lastStationIndex - 1
            let skippedSequenceResolvesAmbiguity = !isDestination && !isEstablishingProgress
                && (1...2).contains(skippedStops) && hasRecentAnchor
                && separation >= 75 && separationFromLaterStops >= 150
                && stations[(lastStationIndex + 1)..<nearest.offset].allSatisfy(\.supportsUndergroundReturnRecovery)
            let usesSkippedSequence = separation < 150 && skippedSequenceResolvesAmbiguity
            let reason: String?
            if isEstablishingProgress && isDestination { reason = "Waiting for reliable journey progress" }
            else if nearest.offset < lastStationIndex
                || (nearest.offset == lastStationIndex && urbanCandidateId != nearest.element.id) {
                reason = "Station already reached or behind trip progress"
            }
            else if !nearest.element.supportsUndergroundReturnRecovery { reason = "Not an underground station" }
            else if expected == nil { reason = "Station timing unavailable" }
            else if !UrbanStationArrivalPolicy.isNearScheduledArrival(expected!, now: now) { reason = "Outside observed journey timing window" }
            else if !location.speed.isFinite || location.speed > 2 { reason = "Reported speed too high" }
            else if departedUrbanStationId == nearest.element.id { reason = "Moving away from station; current presence withheld" }
            else if separation < 150 && !sequenceResolvesAmbiguity && !skippedSequenceResolvesAmbiguity { reason = "Ambiguous between stations" }
            else if distance > UrbanStationArrivalPolicy.radius(accuracy: location.horizontalAccuracy) { reason = "Outside station estimate boundary" }
            else { reason = nil }
            if reason == nil {
                // Sparse fixes at successive stops prove estimated passage of the
                // earlier stop, not presence or arrival at the current one.
                if !isEstablishingProgress && !usesSkippedSequence {
                    if let id = sequenceCandidateId, let at = sequenceCandidateAt,
                       let previous = stations.firstIndex(where: { $0.id == id }),
                       previous > lastStationIndex, nearest.offset == previous + 1,
                       (5...180).contains(location.timestamp.timeIntervalSince(at)) {
                        inferredStationIds = (inferredStationIds ?? []).union([id])
                        lastStationIndex = previous
                    }
                    sequenceCandidateId = nearest.element.id
                    sequenceCandidateAt = location.timestamp
                }
                // A short signal gap at the same intermediate stop need not discard
                // evidence when the two reported positions remain close together.
                let recentJourneyAnchor = arrivalAnchorAt.map {
                    (0...600).contains(location.timestamp.timeIntervalSince($0))
                } ?? false
                let previousLocation = urbanLatitude.flatMap { latitude in
                    urbanLongitude.map { CLLocation(latitude: latitude, longitude: $0) }
                }
                let consistentIntermediate = !isDestination && !isEstablishingProgress
                    && recentJourneyAnchor && urbanCandidateId == nearest.element.id
                    && previousLocation.map {
                        location.distance(from: $0) <= LocationThresholds.Underground.consistentIntermediateMaximumMovement
                    } == true
                let maximumGap = consistentIntermediate
                    ? LocationThresholds.Underground.consistentIntermediateMaximumGap
                    : LocationThresholds.Underground.intermediateMaximumGap
                let inconsistentSkippedReading = usesSkippedSequence && previousLocation.map {
                    location.distance(from: $0) > LocationThresholds.Underground.consistentIntermediateMaximumMovement
                } == true
                if urbanCandidateId != nearest.element.id || urbanReadingCount == nil || inconsistentSkippedReading
                    || urbanLastAt.map({ location.timestamp.timeIntervalSince($0) > maximumGap }) ?? true {
                    urbanCandidateId = nearest.element.id
                    urbanFirstAt = location.timestamp
                    urbanReadingCount = 0
                }
                urbanLastAt = location.timestamp
                urbanLatitude = location.coordinate.latitude
                urbanLongitude = location.coordinate.longitude
                urbanReadingCount = (urbanReadingCount ?? 0) + 1
                let sequenceDetail = usesSkippedSequence
                    ? "; route sequence across \(skippedStops) skipped stop(s); \(urbanReadingCount ?? 0) reading(s)" : ""
                undergroundStatus = "\(nearest.element.name): collecting distinct station readings\(sequenceDetail)"
                // A journey begun underground may never get an initial precise fix.
                // Establish only estimated progress, with stronger repeated evidence.
                let duration = isEstablishingProgress ? 15
                    : isDestination ? UrbanStationArrivalPolicy.destinationConfirmationSeconds
                    : UrbanStationArrivalPolicy.intermediateConfirmationSeconds
                let minimumReadings = isEstablishingProgress ? 3
                    : isDestination ? 2 : UrbanStationArrivalPolicy.intermediateMinimumReadings
                if let first = urbanFirstAt, location.timestamp.timeIntervalSince(first) >= duration,
                   (urbanReadingCount ?? 0) >= minimumReadings {
                    inferredStationIds = (inferredStationIds ?? []).union([nearest.element.id])
                    lastStationIndex = nearest.offset
                    arrivalAnchorStationId = nearest.element.id
                    arrivalAnchorAt = location.timestamp
                    undergroundStatus = "\(nearest.element.name): station progress estimated\(sequenceDetail)"
                }
            } else {
                if nearest.offset <= lastStationIndex {
                    sequenceCandidateId = nil
                    sequenceCandidateAt = nil
                }
                undergroundStatus = "\(nearest.element.name): \(reason!)"
                // A brief drift outside the boundary preserves evidence, but adds no vote
                // and does not refresh its timestamp. Conflicting stations reset it.
                let briefDrift = (reason == "Outside station estimate boundary" && distance <= 300)
                    || (reason == "Ambiguous between stations" && separation >= 75
                        && distance <= UrbanStationArrivalPolicy.radius(accuracy: location.horizontalAccuracy)
                        && !isDestination && !isEstablishingProgress)
                let sameAcceptedStation = nearest.offset == lastStationIndex && distance <= 150
                let recent = urbanLastAt.map { (0...LocationThresholds.Underground.intermediateMaximumGap).contains(location.timestamp.timeIntervalSince($0)) } ?? false
                if departedUrbanStationId == nearest.element.id || urbanCandidateId != nearest.element.id || !recent || !(briefDrift || sameAcceptedStation) {
                    resetUndergroundCandidate()
                }
            }
            return
        }
        resetUndergroundCandidate()
        passageSample = nil
        sequenceCandidateId = nil
        sequenceCandidateAt = nil
        undergroundStatus = nil
        lastReadingAt = location.timestamp
        observeStationExit(location, stations: stations, geometry: geometry)
        guard let nearest = stations.indices.min(by: {
            location.distance(from: stations[$0].location) < location.distance(from: stations[$1].location)
        }), nearest >= lastStationIndex else { return }
        let other = stations.indices.filter { $0 != nearest }
            .map { location.distance(from: stations[$0].location) }.min() ?? .infinity
        var evidence = CurrentStationEvidence()
        if evidence.accepts(stationId: stations[nearest].id, station: stations[nearest].location,
                            location: location, nearestOtherDistance: other, now: now) {
            detectedStationIds.insert(stations[nearest].id)
            lastStationIndex = nearest
            arrivalAnchorStationId = stations[nearest].id
            arrivalAnchorAt = location.timestamp
            if nearest < stations.count - 1, observedDepartureTimes?[stations[nearest].id] == nil {
                departureCandidateId = stations[nearest].id
                departureCandidateAt = location.timestamp
            }
        }
        guard let geometry, let first = stations.first, let last = stations.last else { return }
        let route = geometry.route(from: first.location, to: last.location)
        let corridor = PATCOTrackGeometry(shapes: [route.map { [$0.latitude, $0.longitude] }])
        guard corridor.isNearTrack(location) else { return }
        if let position = PATCOTrackGeometry.projection(of: location, onto: route) {
            // Route order follows this trip's direction. Require the entire uncertainty
            // margin to be beyond the stop, and never infer destination arrival.
            for (index, station) in stations.dropLast().enumerated() {
                guard let stop = PATCOTrackGeometry.projection(of: station.location, onto: route),
                      stop.offset <= 150,
                      position.along - location.horizontalAccuracy > stop.along + 150 else { continue }
                if !detectedStationIds.contains(station.id) {
                    inferredStationIds = (inferredStationIds ?? []).union([station.id])
                }
                lastStationIndex = max(lastStationIndex, index)
            }
        }
        latitude = location.coordinate.latitude
        longitude = location.coordinate.longitude
        positionAt = location.timestamp
    }

    // Coarse coordinates cannot confirm presence. Two forward track positions can
    // support estimated passage, including fixes received between station stops.
    private mutating func observeUndergroundPassage(_ location: CLLocation, stations: [Station],
        geometry: PATCOTrackGeometry?, scheduled: [String: Date], now: Date) -> String? {
        typealias Policy = LocationThresholds.UndergroundPassage
        guard lastStationIndex >= 0, let anchorAt = arrivalAnchorAt,
              (0...Policy.maximumAnchorAge).contains(location.timestamp.timeIntervalSince(anchorAt)),
              location.speed.isFinite, location.speed <= Policy.maximumSpeed,
              let geometry, let first = stations.first, let last = stations.last,
              !completedStationIds.contains(last.id) else {
            passageSample = nil
            return "Track passage pending: requires recent journey evidence and plausible speed"
        }
        let route = geometry.route(from: first.location, to: last.location)
        guard let position = PATCOTrackGeometry.projection(of: location, onto: route),
              position.offset <= Policy.maximumTrackOffset else {
            passageSample = nil
            return "Track passage rejected: outside track corridor"
        }
        let stops = stations.compactMap { station -> (station: Station, along: Double)? in
            guard let stop = PATCOTrackGeometry.projection(of: station.location, onto: route),
                  stop.offset <= Policy.stationMargin else { return nil }
            return (station, stop.along)
        }
        guard stops.count == stations.count,
              zip(stops, stops.dropFirst()).allSatisfy({ $0.along < $1.along }),
              let nearest = stops.min(by: { abs($0.along - position.along) < abs($1.along - position.along) }),
              nearest.station.supportsUndergroundReturnRecovery,
              let expected = expectedArrival(at: nearest.station.id, scheduled: scheduled, now: now),
              UrbanStationArrivalPolicy.isNearScheduledArrival(expected, now: now) else {
            passageSample = nil
            return "Track passage rejected: route geometry, station type, or timing ineligible"
        }
        let sample = PassageSample(routeIDs: stations.map(\.id), along: position.along, at: location.timestamp)
        // Start only near a station, not from an arbitrary coarse point in a tunnel.
        let seed = location.distance(from: nearest.station.location) <= Policy.stationMargin ? sample : nil
        guard let previous = passageSample, previous.routeIDs == sample.routeIDs,
              location.timestamp.timeIntervalSince(previous.at) <= Policy.readingGap.upperBound else {
            passageSample = seed
            return seed == nil ? "Track passage pending: requires a station-adjacent starting fix"
                : "Track passage pending: collecting forward location evidence"
        }
        let elapsed = location.timestamp.timeIntervalSince(previous.at)
        let advance = position.along - previous.along
        guard advance >= -Policy.maximumBackwardDrift,
              advance <= Policy.maximumAdvance,
              elapsed > 0, advance / elapsed <= Policy.maximumSpeed else {
            passageSample = nil
            return "Track passage rejected: backward movement or implausible location jump"
        }
        guard Policy.readingGap.contains(elapsed), advance >= Policy.minimumAdvance else {
            return "Track passage pending: insufficient forward movement or elapsed time"
        }
        let crossed = stops.enumerated().filter {
            $0.element.along >= previous.along - Policy.stationMargin
                && $0.element.along < position.along - Policy.stationMargin
        }
        let corridor = stops.filter {
            $0.along >= previous.along - Policy.stationMargin && $0.along <= position.along
        }
        guard corridor.allSatisfy({ $0.station.supportsUndergroundReturnRecovery }),
              crossed.count <= Policy.maximumPassedStops else {
            passageSample = nil
            return "Track passage rejected: surface station or too many crossed stops"
        }
        let passed = crossed.filter {
            $0.offset > lastStationIndex && $0.element.station.id != last.id
                && expectedArrival(at: $0.element.station.id, scheduled: scheduled, now: now).map {
                    UrbanStationArrivalPolicy.isNearScheduledArrival($0, now: now)
                } == true
        }
        passageSample = seed
        guard let furthest = passed.last else { return "Track passage pending: no new intermediate stop behind location" }
        inferredStationIds = (inferredStationIds ?? []).union(passed.map { $0.element.station.id })
        lastStationIndex = furthest.offset
        // Do not refresh ETA anchors, invent departure times, or expose a current
        // station: the evidence only says these intermediate stops are behind us.
        return "Estimated passed \(passed.map { $0.element.station.name }.joined(separator: ", ")); "
            + "forward track evidence \(Int(advance)) m over \(Int(elapsed)) sec; "
            + "track offset \(Int(position.offset)) m; accuracy \(Int(location.horizontalAccuracy)) m"
    }

    private mutating func observeStationExit(_ location: CLLocation, stations: [Station], geometry: PATCOTrackGeometry?) {
        guard let id = departureCandidateId, let at = departureCandidateAt else { return }
        guard (0...60).contains(location.timestamp.timeIntervalSince(at)),
              let station = stations.dropLast().first(where: { $0.id == id }) else {
            departureCandidateId = nil
            departureCandidateAt = nil
            return
        }
        guard let geometry, let first = stations.first, let last = stations.last else { return }
        let route = geometry.route(from: first.location, to: last.location)
        guard let position = PATCOTrackGeometry.projection(of: location, onto: route),
              let stop = PATCOTrackGeometry.projection(of: station.location, onto: route),
             position.offset + location.horizontalAccuracy <= 100, stop.offset <= 150 else { return }
        let distanceBeyond = position.along - stop.along
        guard distanceBeyond - location.horizontalAccuracy > 150 else { return }
        // A distant fix after a signal gap proves passage, not a departure time.
        if distanceBeyond <= 500, observedDepartureTimes?[id] == nil {
            var times = observedDepartureTimes ?? [:]
            times[id] = location.timestamp
            observedDepartureTimes = times
        }
        departureCandidateId = nil
        departureCandidateAt = nil
    }
}
