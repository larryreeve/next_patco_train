import Combine
import CoreLocation
import Foundation

#if PATCO_BLUETOOTH_ENABLED
import CoreBluetooth

// Bounded counters, separate from both arrival decisions and learned votes.
@MainActor
final class StationLearningLog {
    static let shared = StationLearningLog()
    struct Row: Codable {
        let station: String
        let direction: String
        var outcomes: [String: Int] = [:]
        var formats: [String: Int] = [:]
        var marks = 0
        var scheduledCallbacks = 0
        var scanChecks = 0
    }
    private let key = "stationLearningCounters.v1"
    private var rows: [String: Row] = [:]
    private var pending: Task<Void, Never>?

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([String: Row].self, from: data) {
            rows = saved
        }
    }

    func clear() {
        pending?.cancel()
        pending = nil
        rows.removeAll()
        UserDefaults.standard.removeObject(forKey: key)
    }

    func flush() {
        guard pending != nil else { return }
        pending?.cancel()
        pending = nil
        if let data = try? JSONEncoder().encode(rows) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    var snapshot: [Row] {
        rows.values.sorted { ($0.station, $0.direction) < ($1.station, $1.direction) }
    }

    func record(session: JourneyProgressSession, now: Date, station: String? = nil,
                outcome: String? = nil, payload: Data? = nil, marked: Bool = false) {
        let route = BluetoothStationTestPolicy.orderedStations(for: session)
        let direction = UndergroundFingerprintLearner.direction(for: route)?.rawValue ?? "unknown"
        let underground = BluetoothStationEvidence.undergroundStations
        // Scheduled proximity is a debugging window only, never a station assignment.
        let nearest = session.stops.filter { underground.contains($0.name) && abs($0.arrival.timeIntervalSince(now)) <= 60 }
            .min { abs($0.arrival.timeIntervalSince(now)) < abs($1.arrival.timeIntervalSince(now)) }
        let name = station.flatMap { underground.contains($0) ? $0 : nil } ?? nearest?.name ?? "Unassigned"
        let id = direction + ":" + name
        var row = rows[id] ?? Row(station: name, direction: direction)
        if marked {
            row.marks += 1
        } else if let outcome {
            row.outcomes[outcome, default: 0] += 1
            if station == nil, nearest != nil { row.scheduledCallbacks += 1 }
            if outcome == "Unsupported format", let payload {
                let family = payload.starts(with: [0x2e, 0x01, 0x15, 0x49]) ? "Same prefix" :
                    (payload.starts(with: [0x2e, 0x01]) ? "Same manufacturer, other prefix" : "Other manufacturer")
                let size = payload.count <= 31 ? "\(payload.count) bytes" : "over 31 bytes"
                row.formats[family + ", " + size, default: 0] += 1
            }
        } else {
            row.scanChecks += 1
        }
        rows[id] = row
        if pending == nil {
            pending = Task {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                self.flush()
            }
        }
    }
}

// Only completed brackets backed by original signals can support promotion.
// Peripheral identifiers stay in memory for one ride.
@MainActor
final class UndergroundDiscovery {
    static let shared = UndergroundDiscovery()
    private let key = "undergroundDiscovery.v1"
    private let lifetime: TimeInterval = 30 * 86400
    private typealias Evidence = BluetoothStationEvidence
    private struct Proof: Codable {
        let station: String
        let date: Date
        let fraction: Double
    }
    private struct Sample: Codable {
        let first: Date
        var last: Date
        var count = 1
        var peak: Int
        let bytes: Int
        let surveyedFormat: Bool
        var nearby: Set<String> = []
        var followsRider = false
        var proof: Proof?
        var timingMiss: Proof?
        var demotedAt: Date?
        var quarantined: Bool?
    }
    private struct Ride: Codable {
        let token: String
        let date: Date
        let direction: String
        let route: [String]
        var direct: [String: Date] = [:]
        var hits: Set<String> = []
        var samples: [String: Sample] = [:]

        func bracket(_ station: String) -> (Date, Date)? {
            guard let i = route.firstIndex(of: station), i > 0, i + 1 < route.count,
                  direct[station] == nil,
                  let before = direct[route[i - 1]], let after = direct[route[i + 1]],
                  (30...600).contains(after.timeIntervalSince(before)) else { return nil }
            return (before, after)
        }
    }

    struct Summary: Encodable {
        struct Observation: Encodable {
            let direction: String
            let station: String?
            let basis: String
            let observations: Int
            let peakRSSI: Int
            let spanSeconds: Int
            let lastSeen: Date
        }
        struct Candidate: Encodable {
            let sha256Base64: String
            let payloadBytes: Int
            let surveyedFormat: Bool
            let status: String
            let independentTripsByDirection: [String: Int]
            let promotions: [String: String]
            let qualifyingTripsByDirection: [String: Int]
            let timingDemotions: [String: Date]
            let observations: [Observation]
        }
        struct Reliability: Encodable {
            let station: String
            let sha256Base64: String
            let direction: String
            let detectedTrips: Int
            let observedOpportunities: Int
            let bracketedMisses: Int
        }
        let candidates: [Candidate]
        let builtInReliability: [Reliability]
        let note = "Discovery counts are not votes. Promotion requires two independent, consistent, fully qualified brackets in one direction. Opportunities require a built-in observation or both adjacent stops."
    }

    private var rides: [Ride] = []
    private var current: String?
    private var radios: [String: Set<String>] = [:]
    private var pending: Task<Void, Never>?
    private var dirty = false
    private var rejected: Set<String> = []
    private var previous: (station: String, time: Date, radio: String)?
    private var pendingBursts: [String: (radio: String, start: Date, end: Date)] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Ride].self, from: data) {
            rides = saved
        }
        prune(Date())
    }

    private func prune(_ now: Date) {
        rides.removeAll { now.timeIntervalSince($0.date) >= lifetime }
        rejected.removeAll()
        for hash in Set(rides.flatMap { $0.samples.keys }) where conflicts(hash) {
            rejected.insert(hash)
        }
    }

    private func conflicts(_ hash: String) -> Bool {
        var places = Set<String>()
        for ride in rides {
            guard let sample = ride.samples[hash] else { continue }
            if sample.followsRider || sample.quarantined == true { return true }
            if let proof = sample.proof { places.insert(proof.station) }
            places.formUnion(sample.nearby)
        }
        return places.count > 1
    }

    private func scheduleSave() {
        dirty = true
        guard pending == nil else { return }
        pending = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self.flush()
        }
    }

    func flush() {
        pending?.cancel()
        pending = nil
        if dirty, let data = try? JSONEncoder().encode(rides) {
            UserDefaults.standard.set(data, forKey: key)
            dirty = false
        }
    }

    // Return true only to veto a conflicting signal, never to promote one.
    func observe(_ payload: Data, radio: String, rssi: Int, now: Date, session: JourneyProgressSession,
                 direction: UndergroundFingerprintLearner.Direction, route: [String],
                 direct: BluetoothStationEvidence.Candidate?) -> Bool {
        guard (-127 ... -1).contains(rssi) else { return false }
        let underground = Evidence.undergroundStations
        let hash = UndergroundFingerprintLearner.digest(payload)
        if current != session.key {
            previous = nil
            pendingBursts.removeAll()
            current = session.key
            radios.removeAll()
            prune(now)
            let token = UndergroundFingerprintLearner.digest(Data(session.key.utf8))
            if let i = rides.firstIndex(where: { $0.token == token }) {
                let existing = rides.remove(at: i)
                rides.append(existing)
            } else {
                if rides.count >= 64 { rides.removeFirst() }
                rides.append(Ride(token: token, date: session.departure, direction: direction.rawValue, route: route))
            }
        }
        guard let i = rides.indices.last, rides[i].direction == direction.rawValue else { return false }
        if let direct {
            guard underground.contains(direct.station), route.contains(direct.station) else { return false }
            if rides[i].hits.insert(hash).inserted {
                if rides[i].direct[direct.station] == nil { rides[i].direct[direct.station] = now }
                for id in Array(rides[i].samples.keys) {
                    guard let sample = rides[i].samples[id], (0...8).contains(now.timeIntervalSince(sample.last)) else { continue }
                    rides[i].samples[id]?.nearby.insert(direct.station)
                    if conflicts(id) { rejected.insert(id) }
                }
                scheduleSave()
            }
            return false
        }
        let encoded = payload.base64EncodedString()
        guard !Evidence.candidates.contains(where: {
            $0.peripheralID == radio || $0.manufacturerDataBase64 == encoded
        }), (3...512).contains(payload.count), rssi >= -75 else { return rejected.contains(hash) }

        // Restrict unknown signals to underground stop windows or an open
        // underground segment after a direct mark. Never cross a surface stop.
        let endpoints = [JourneyProgressSession.Stop(name: session.originName, arrival: session.departure),
                         JourneyProgressSession.Stop(name: session.destinationName, arrival: session.arrival)]
        let nearest = (session.stops + endpoints).min { abs($0.arrival.timeIntervalSince(now)) < abs($1.arrival.timeIntervalSince(now)) }
        let inWindow = nearest.map { underground.contains($0.name) && abs($0.arrival.timeIntervalSince(now)) <= 60 } ?? false
        let last = rides[i].direct.max { $0.value < $1.value }
        let inSegment = last.map { mark in
            guard let index = route.firstIndex(of: mark.key), index + 1 < route.count,
                  underground.contains(route[index + 1]) else { return false }
            return (0...600).contains(now.timeIntervalSince(mark.value))
        } ?? false
        guard inWindow || inSegment, nearest.map({ underground.contains($0.name) }) ?? true,
              rides[i].samples[hash] != nil || rides[i].samples.count < 64 else { return rejected.contains(hash) }
        var sample = rides[i].samples[hash] ?? Sample(first: now, last: now, count: 0, peak: rssi,
            bytes: payload.count, surveyedFormat: UndergroundFingerprintLearner.surveyedFormat(payload))
        guard sample.count == 0 || now.timeIntervalSince(sample.last) >= 2 else { return rejected.contains(hash) }
        sample.last = now
        sample.peak = max(sample.peak, rssi)
        sample.count += 1
        if let last, (0...8).contains(now.timeIntervalSince(last.value)) { sample.nearby.insert(last.key) }
        rides[i].samples[hash] = sample
        if radios[radio] != nil || radios.count < 64 {
            radios[radio, default: []].insert(hash)
        }
        let related = radios[radio] ?? [hash]
        let places = Set(related.flatMap { rides[i].samples[$0]?.nearby ?? [] })
        if places.count > 1 || (sample.last.timeIntervalSince(sample.first) >= 180 &&
            rides[i].direct.values.contains(where: { $0 > sample.first && $0 < sample.last })) {
            for id in related {
                rides[i].samples[id]?.followsRider = true
                rejected.insert(id)
            }
        }
        if conflicts(hash) { rejected.insert(hash) }
        scheduleSave()
        return rejected.contains(hash)
    }

    func quarantine(_ hash: String) {
        rejected.insert(hash)
        pendingBursts[hash] = nil
        for index in rides.indices where rides[index].samples[hash] != nil {
            rides[index].samples[hash]?.quarantined = true
        }
        scheduleSave()
    }

    func recordBurst(_ burst: (hash: String, start: Date), radio: String, now: Date) {
        guard let previous, previous.radio != radio, burst.start.timeIntervalSince(previous.time) > 8,
              let sample = rides.last?.samples[burst.hash], sample.surveyedFormat,
              sample.nearby.isEmpty, !rejected.contains(burst.hash) else { return }
        if let pending = pendingBursts[burst.hash], pending.radio != radio {
            quarantine(burst.hash)
            return
        }
        pendingBursts[burst.hash] = (radio, burst.start, now)
    }

    func confirmBuiltIn(_ station: String, radio: String, now: Date, trip: String) {
        guard current == trip, let index = rides.indices.last,
              Evidence.undergroundStations.contains(station) else { return }
        defer {
            previous = (station, now, radio)
            pendingBursts.removeAll()
        }
        let ride = rides[index]
        guard let previous, previous.radio != radio,
              let first = ride.route.firstIndex(of: previous.station),
              let last = ride.route.firstIndex(of: station), last == first + 2 else { return }
        let middle = ride.route[first + 1]
        let line = Evidence.westboundUnderground
        let span = now.timeIntervalSince(previous.time)
        // Require physical adjacency as well as adjacency in the selected trip.
        guard let m = line.firstIndex(of: middle), m > 0, m + 1 < line.count,
              Set([line[m - 1], line[m + 1]]) == Set([previous.station, station]),
              ride.direct[middle] == nil, (30...600).contains(span) else { return }
        for (hash, burst) in pendingBursts {
            guard burst.radio != radio, let sample = ride.samples[hash],
                  !rejected.contains(hash), sample.nearby.isEmpty,
                  sample.first.timeIntervalSince(previous.time) > 8,
                  now.timeIntervalSince(sample.last) > 8 else { continue }
            let midpoint = burst.start.addingTimeInterval(burst.end.timeIntervalSince(burst.start) / 2)
            let fraction = midpoint.timeIntervalSince(previous.time) / span
            let proof = Proof(station: middle, date: midpoint, fraction: fraction)
            if recordTimingConflict(hash, proof: proof, index: index, now: now) { continue }
            guard (0.2...0.8).contains(fraction) else { continue }
            rides[index].samples[hash]?.proof = proof
            if conflicts(hash) { quarantine(hash) }
            scheduleSave()
        }
    }

    private func independent(_ a: Date, _ b: Date) -> Bool {
        !PATCOClock.calendar.isDate(a, inSameDayAs: b) && abs(a.timeIntervalSince(b)) >= 43200
    }

    // Compare only complete, built-in-bracketed observations. An absent signal,
    // a schedule delay or another callback on the same trip is not a strike.
    private func recordTimingConflict(_ hash: String, proof: Proof, index: Int, now: Date) -> Bool {
        let ride = rides[index]
        let history = rides.indices.filter {
            rides[$0].direction == ride.direction && rides[$0].token != ride.token &&
                (0..<lifetime).contains(now.timeIntervalSince(rides[$0].date))
        }
        let samples = history.compactMap { rides[$0].samples[hash] }
        let prior = samples.compactMap { sample -> Proof? in
            guard sample.nearby.isEmpty, sample.timingMiss == nil, let vote = sample.proof,
                  vote.station == proof.station, (0..<lifetime).contains(now.timeIntervalSince(vote.date))
            else { return nil }
            return vote
        }
        guard let first = prior.map(\.date).min(), let last = prior.map(\.date).max(),
              independent(first, last),
              !(0.2...0.8).contains(proof.fraction) ||
                prior.contains(where: { abs($0.fraction - proof.fraction) > 0.15 })
        else { return false }
        let repeated = samples.compactMap(\.timingMiss).contains {
            $0.station == proof.station && (0..<lifetime).contains(now.timeIntervalSince($0.date))
                && independent($0.date, proof.date)
        }
        if !repeated {
            rides[index].samples[hash]?.timingMiss = proof
            scheduleSave()
            // Retain the existing 15% consistency veto for an in-window outlier.
            return false
        }
        for i in history + [index] {
            rides[i].samples[hash]?.proof = nil
            rides[i].samples[hash]?.timingMiss = nil
        }
        rides[index].samples[hash]?.demotedAt = now
        scheduleSave()
        flush()
        return true
    }

    // Recompute from retained proofs so expiry and conflicts revoke trust.
    private func qualification(_ hash: String, direction: String, now: Date,
                               excluding token: String? = nil) -> (station: String?, count: Int) {
        guard !rejected.contains(hash), !conflicts(hash) else { return (nil, 0) }
        var votes: [(String, Proof)] = []
        for ride in rides where ride.direction == direction && ride.token != token {
            guard let sample = ride.samples[hash], let proof = sample.proof, sample.nearby.isEmpty,
                  (0..<lifetime).contains(now.timeIntervalSince(proof.date)) else { continue }
            votes.append((ride.token, proof))
        }
        votes.sort { $0.1.date < $1.1.date }
        var independent: [Date] = []
        for (_, proof) in votes {
            if let last = independent.last,
               PATCOClock.calendar.isDate(last, inSameDayAs: proof.date) || proof.date.timeIntervalSince(last) < 43200 {
                continue
            }
            independent.append(proof.date)
        }
        // All retained brackets must agree within 15% of the segment duration.
        let fractions = votes.map { $0.1.fraction }
        guard independent.count >= 2, let low = fractions.min(), let high = fractions.max(),
              high - low <= 0.15 else { return (nil, independent.count) }
        return (votes.first?.1.station, independent.count)
    }

    func promotedStation(_ hash: String, direction: String, trip: String, now: Date) -> String? {
        guard current == trip, let ride = rides.last, ride.direction == direction else { return nil }
        return qualification(hash, direction: direction, now: now, excluding: ride.token).station
    }

    func summary() -> Summary {
        flush()
        let now = Date()
        let active = rides.filter { (0..<lifetime).contains(now.timeIntervalSince($0.date)) }
        var reliability: [Summary.Reliability] = []
        for item in Evidence.candidates {
            guard let data = Data(base64Encoded: item.manufacturerDataBase64) else { continue }
            let hash = UndergroundFingerprintLearner.digest(data)
            for direction in ["eastbound", "westbound"] {
                let eligible = active.filter { $0.direction == direction && $0.route.contains(item.station) }
                let misses = eligible.filter { $0.bracket(item.station) != nil }.count
                reliability.append(.init(station: item.station, sha256Base64: hash, direction: direction,
                    detectedTrips: eligible.filter { $0.hits.contains(hash) }.count,
                    observedOpportunities: eligible.filter { $0.direct[item.station] != nil }.count + misses,
                    bracketedMisses: misses))
            }
        }
        var candidates: [Summary.Candidate] = []
        for hash in Set(active.flatMap { $0.samples.keys }).sorted() {
            var observations: [Summary.Observation] = []
            var places = Set<String>()
            var independent: [String: [Date]] = [:]
            var example: Sample?
            var mobile = false
            for ride in active.sorted(by: { $0.date < $1.date }) {
                guard let sample = ride.samples[hash] else { continue }
                example = sample
                mobile = mobile || sample.followsRider
                places.formUnion(sample.nearby)
                var station = sample.nearby.count == 1 ? sample.nearby.first : nil
                var basis = station == nil ? "Unassigned" : "Near built-in signal"
                if sample.nearby.isEmpty {
                    for stop in ride.route where Evidence.undergroundStations.contains(stop) {
                        guard let (before, after) = ride.bracket(stop),
                              sample.first.timeIntervalSince(before) > 8,
                              after.timeIntervalSince(sample.last) > 8 else { continue }
                        station = stop
                        basis = "Between direct neighboring stops"
                        break
                    }
                }
                if let station { places.insert(station) }
                observations.append(.init(direction: ride.direction, station: station, basis: basis,
                    observations: sample.count, peakRSSI: sample.peak,
                    spanSeconds: Int(sample.last.timeIntervalSince(sample.first)), lastSeen: sample.last))
                if !independent[ride.direction, default: []].contains(where: {
                    PATCOClock.calendar.isDate($0, inSameDayAs: ride.date) || abs($0.timeIntervalSince(ride.date)) < 43200
                }) {
                    independent[ride.direction, default: []].append(ride.date)
                }
            }
            guard let example else { continue }
            var promotions: [String: String] = [:]
            var counts: [String: Int] = [:]
            var demotions: [String: Date] = [:]
            for direction in ["eastbound", "westbound"] {
                let result = qualification(hash, direction: direction, now: now)
                counts[direction] = result.count
                promotions[direction] = result.station
                demotions[direction] = active.filter { $0.direction == direction }
                    .compactMap { $0.samples[hash]?.demotedAt }.max()
            }
            let status = mobile ? "Rejected: possible traveling signal" :
                (rejected.contains(hash) || conflicts(hash) ? "Quarantined" :
                 (!promotions.isEmpty ? "Trusted for future trips" : "Unverified"))
            candidates.append(.init(sha256Base64: hash, payloadBytes: example.bytes,
                surveyedFormat: example.surveyedFormat, status: status,
                independentTripsByDirection: independent.mapValues(\.count), promotions: promotions,
                qualifyingTripsByDirection: counts, timingDemotions: demotions, observations: observations))
        }
        return Summary(candidates: candidates, builtInReliability: reliability)
    }
}

// Observation only: this object has no route or arrival mutation dependencies.
@MainActor
final class BluetoothStationObserver: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate {
    static let shared = BluetoothStationObserver()
    @Published private(set) var status = "Bluetooth waits for trip tracking"
    @Published private(set) var marks: BluetoothStationMarks?
    private var central: CBCentralManager?
    private var session: JourneyProgressSession?
    private var foreground = false
    private var lifecycle = "unknown"
    private var location: CLLocation?
    private var evidence = BluetoothStationEvidence()
    private var learner = UndergroundFingerprintLearner()
    private var timer: Task<Void, Never>?
    private var lastLogged: [String: Date] = [:]
    private var diagnostics = BluetoothTripDiagnostics()
    private var candidates = BluetoothCandidateCollector()
    private var scanID: String?
    private var scanStartedAt: Date?
    private var scanCallbackCount = 0
    private var backgroundCallbackRecorded = false
    private var lastGate: String?
    private var summaryWritten = true
    private var gpsDetectedStations: Set<String> = []
    private var lastTickAt: Date?
    private static let stations: [Station] = {
        guard let url = Bundle.main.url(forResource: "patco_schedule", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let feed = try? PATCOFeedCache.decodeValidatedFeed(data) else { return [] }
        return feed.stops
    }()

    // Only an explicit tracking action may cause the system permission prompt.
    func requestPermissionForTracking() {
        guard BluetoothReleaseAvailability.isEnabled,
              CBCentralManager.authorization == .notDetermined, central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func update(session: JourneyProgressSession?, foreground: Bool, location: CLLocation?, lifecycle: String? = nil) {
        guard BluetoothReleaseAvailability.isEnabled else { return }
        let changedSession = self.session?.key != session?.key
        let nextLifecycle = lifecycle ?? (foreground ? "active" : "notActive")
        let changedPhase = self.lifecycle != nextLifecycle
        if changedSession {
            stop(reason: "Tracking session changed")
            finishSummary(reason: "Tracking session changed")
            diagnostics = BluetoothTripDiagnostics()
            candidates = BluetoothCandidateCollector()
            gpsDetectedStations = []
            summaryWritten = true
            lastGate = nil
            if let key = session?.key {
                let saved = UserDefaults.standard.data(forKey: "bluetoothStationMarks")
                    .flatMap { try? JSONDecoder().decode(BluetoothStationMarks.self, from: $0) }
                marks = saved?.sessionKey == key ? saved : BluetoothStationMarks(sessionKey: key)
            } else {
                marks = nil
            }
        }
        self.session = session
        self.foreground = foreground
        self.lifecycle = nextLifecycle
        self.location = location
        if summaryWritten, session?.isActive() == true, BluetoothStationTestPolicy.hasCandidates(session: session) {
            summaryWritten = false
            record("Bluetooth trip monitoring started",
                detail: "\(session!.originName) to \(session!.destinationName); \(marks?.stations.count ?? 0) restored Bluetooth marks; counters start with this monitoring run",
                at: Date(), includeSummary: true)
        }
        if changedPhase, session != nil {
            backgroundCallbackRecorded = false
            record("Bluetooth app lifecycle", detail: "App entered \(nextLifecycle); scan eligibility will be rechecked", at: Date(), includeSummary: true)
        }
        reconcile()
    }

    func updateGPSStations(_ stations: Set<String>, journeyID: String?) {
        guard let journeyID, journeyID == session?.key else { return }
        gpsDetectedStations.formUnion(stations)
    }

    private var allowed: Bool {
        BluetoothReleaseAvailability.isEnabled && BluetoothStationTestPolicy.canScan(
            foreground: foreground, session: session, location: location, stations: Self.stations, now: Date())
    }

    private func reconcile() {
        guard BluetoothReleaseAvailability.isEnabled else { return }
        guard BluetoothStationTestPolicy.shouldMonitor(foreground: foreground, session: session, now: Date()) else {
            let reason = session?.isActive() == true ? "No underground stations on route" : "Tracking inactive or expired"
            stop(reason: reason)
            finishSummary(reason: reason)
            setStatus(session?.isActive() != true
                ? "Bluetooth waits for trip tracking"
                : !BluetoothStationTestPolicy.hasCandidates(session: session) ? "No registered Bluetooth signals for this route"
                : "Bluetooth waits for trip tracking")
            return
        }
        // Keep checking freshness even while GPS is usable, so a stale fix can
        // activate fallback without another location callback.
        if timer == nil {
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    guard let delay = self?.monitorDelay() else { return }
                    do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                    catch { return }
                    self?.tick()
                }
            }
        }
        guard allowed else {
            gateChanged("Usable GPS; Bluetooth paused")
            stopScanning(reason: "Usable GPS")
            setStatus("Location available; Bluetooth not scanning")
            return
        }
        if central == nil {
            guard CBCentralManager.authorization == .allowedAlways else {
                gateChanged("Bluetooth authorization: \(authorizationDescription)")
                setStatus("Bluetooth permission is off; enable it in Settings to help detect station arrivals")
                return
            }
            central = CBCentralManager(delegate: self, queue: .main,
                options: [CBCentralManagerOptionShowPowerAlertKey: false])
            return
        }
        guard let central else { return }
        switch central.state {
        case .poweredOn:
            let now = Date()
            if let session, let fix = PhoneLocationPresentation.current(location, now: now),
               BluetoothStationTestPolicy.overlapsUndergroundStation(fix, session: session, stations: Self.stations, now: now) {
                gateChanged("Near underground route station; Bluetooth and GPS overlap")
            } else {
                gateChanged("Location unavailable or unusable; Bluetooth eligible")
            }
            guard !central.isScanning else { return }
            evidence = BluetoothStationEvidence()
            lastLogged = [:]
            central.scanForPeripherals(withServices: [CBUUID(string: "00009800-0000-1000-8000-00177A000002")],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            scanID = UUID().uuidString
            scanStartedAt = Date()
            scanCallbackCount = 0
            backgroundCallbackRecorded = false
            record("Bluetooth scan requested", detail: "Service-filtered scan requested; a request does not confirm packet delivery", at: Date())
            let unsupported = BluetoothStationEvidence.unsupportedStations.sorted().joined(separator: ", ")
            let coverage = unsupported.isEmpty ? "All underground stations have candidate signatures" : "No direct signature for \(unsupported)"
            record("Bluetooth station coverage", detail: "\(BluetoothStationEvidence.candidates.count) registered station signatures; \(coverage). Direct proximity marks only; no inferred stops or departures. Signal loss does not confirm departure.", at: Date())
            setStatus(foreground ? "Listening for Bluetooth station signals" : "Listening for station signals in background")
        case .poweredOff: stopScanning(reason: "Bluetooth powered off"); setStatus("Bluetooth is off")
        case .unauthorized: stopScanning(reason: "Bluetooth unauthorized"); setStatus("Bluetooth permission is off in Settings")
        case .unsupported: stopScanning(reason: "Bluetooth unsupported"); setStatus("Bluetooth unavailable")
        case .unknown, .resetting: stopScanning(reason: "Bluetooth state unknown or resetting"); setStatus("Waiting for Bluetooth")
        @unknown default: stopScanning(reason: "Unknown Bluetooth state"); setStatus("Bluetooth unavailable")
        }
    }

    private func stop(reason: String) {
        timer?.cancel()
        timer = nil
        lastTickAt = nil
        stopScanning(reason: reason)
    }

    private func stopScanning(reason: String) {
        if scanID != nil { UndergroundDiscovery.shared.flush() }
        if DiagnosticCollection.bluetooth.enabled { StationLearningLog.shared.flush() }
        let hadScan = scanID != nil || central?.isScanning == true
        if central?.isScanning == true { central?.stopScan() }
        if hadScan {
            let duration = scanStartedAt.map { Int(max(0, Date().timeIntervalSince($0))) } ?? 0
            record("Bluetooth scan stopped", detail: "\(reason); \(scanCallbackCount) callbacks in \(duration) sec; zero callbacks does not prove no nearby devices", at: Date())
        }
        scanID = nil
        scanStartedAt = nil
        learner.resetScan()
        evidence = BluetoothStationEvidence()
        lastLogged = [:]
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        record("Bluetooth radio state", detail: "State \(radioDescription); authorization \(authorizationDescription)", at: Date())
        reconcile()
    }

    private func expectedUndergroundStop(_ station: String, route: [String], trip: String) -> Bool {
        let confirmed = gpsDetectedStations.union(marks?.stations(for: trip) ?? [])
        guard let last = route.lastIndex(where: { confirmed.contains($0) }),
              last + 1 < route.count, route[last + 1] == station else { return false }
        let line = BluetoothStationEvidence.westboundUnderground
        guard let from = line.firstIndex(of: route[last]), let to = line.firstIndex(of: station)
        else { return false }
        return abs(from - to) == 1
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let now = Date()
        guard allowed else {
            ignored(reason: "Scanning not eligible", at: now)
            reconcile()
            return
        }
        guard central.isScanning, let session else {
            ignored(reason: "No active scan or tracking session", at: now)
            return
        }
        let logging = DiagnosticCollection.bluetooth.enabled
        if logging { scanCallbackCount += 1 }
        let logCallback = scanCallbackCount == 1 || (!foreground && !backgroundCallbackRecorded)
        if !foreground { backgroundCallbackRecorded = true }
        defer {
            if logging && logCallback {
                record("Bluetooth callback received",
                    detail: "First callback in this scan/lifecycle period; app \(lifecycle); \(scanStartedAt.map { Int(max(0, now.timeIntervalSince($0))) } ?? 0) sec since scan request",
                    at: now, observed: true)
            }
        }
        let orderedStations = BluetoothStationTestPolicy.orderedStations(for: session)
        let stations = Set(orderedStations)
        let payload = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let radio = peripheral.identifier.uuidString
        var match = evidence.observe(peripheralID: radio,
            rssi: RSSI.intValue, at: now, routeStations: stations,
            manufacturerData: payload)
        var method = evidence.lastMatchMethod
        var diagnosticOutcome = "Missing manufacturer data"
        var diagnosticStation: String?
        let direction = UndergroundFingerprintLearner.direction(for: orderedStations)
        var rejected = false
        if now >= session.departure, let direction,
           let data = payload ?? match.flatMap({ Data(base64Encoded: $0.candidate.manufacturerDataBase64) }),
           match != nil || evidence.lastDecision == .unrecognizedFingerprint {
            rejected = UndergroundDiscovery.shared.observe(data, radio: radio, rssi: RSSI.intValue,
                now: now, session: session, direction: direction, route: orderedStations, direct: match?.candidate)
        }
        if rejected {
            diagnosticOutcome = "Traveling or multi-station signal"
        } else if let payload, now >= session.departure, let direction,
           evidence.lastDecision != .conflictingFingerprint {
            let eligible = evidence.lastDecision == .unrecognizedFingerprint &&
                UndergroundFingerprintLearner.surveyedFormat(payload)
            let discovery = UndergroundDiscovery.shared
            let promotion = eligible ? discovery.promotedStation(UndergroundFingerprintLearner.digest(payload),
                direction: direction.rawValue, trip: session.key, now: now) : nil
            let learned = learner.observe(payload: payload, radio: radio, rssi: RSSI.intValue,
                at: now, trip: session.key, direction: direction, route: stations, location: location, stations: Self.stations,
                bracketStation: promotion, collectBurst: eligible)
            if let burst = learner.unanchoredBurst {
                discovery.recordBurst(burst, radio: radio, now: now)
            }
            if learner.quarantineDiscovery {
                discovery.quarantine(UndergroundFingerprintLearner.digest(payload))
            }
            diagnosticOutcome = learner.outcome
            diagnosticStation = learner.outcomeStation
            if logging, let event = learner.event, diagnostics.shouldLog("learning." + event, at: now, interval: 120) {
                record("Bluetooth fingerprint learning", detail: event, at: now)
            }
            if let learned, match == nil, evidence.lastDecision == .unrecognizedFingerprint {
                if let promotion, !expectedUndergroundStop(promotion, route: orderedStations, trip: session.key) {
                    diagnosticOutcome = "Promoted signal is not the next confirmed-route stop"
                } else {
                    match = learned
                    method = learner.matchMethod
                }
            }
        } else if payload != nil {
            diagnosticOutcome = now < session.departure ? "Before departure" :
                (evidence.lastDecision == .conflictingFingerprint ? "Conflicting fingerprint" : "Unknown direction")
        }
        if logging {
            StationLearningLog.shared.record(session: session, now: now, station: diagnosticStation,
                                             outcome: diagnosticOutcome, payload: payload)
        }
        guard let reading = match else {
            guard DiagnosticCollection.bluetooth.enabled else { return }
            if [.unknownDevice, .unrecognizedFingerprint, .conflictingFingerprint].contains(evidence.lastDecision),
               let candidate = candidates.observe(id: peripheral.identifier.uuidString,
                    name: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name,
                    services: ((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []) +
                        (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])).map(\.uuidString),
                    manufacturerData: advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
                    rssi: RSSI.intValue, at: now) {
                record("Bluetooth candidate observed", detail: "Unverified device; no station assigned; service-filtered discovery; \(evidence.lastDecision.rawValue)",
                    at: now, observed: true, candidate: candidate)
            }
            ignored(reason: evidence.lastDecision.rawValue, at: now, rssi: RSSI.intValue,
                station: evidence.lastMatchedStation, matchMethod: evidence.lastMatchMethod)
            return
        }
        let result = marks?.record(reading, sessionKey: session.key,
            orderedStations: orderedStations) ?? .wrongJourney
        if logging { diagnostics.received(outcome: result.rawValue, at: now) }
        if result == .marked, let marks {
            if method == .manufacturerFingerprint, (-75 ... -1).contains(RSSI.intValue),
               now >= session.departure, direction != nil {
                UndergroundDiscovery.shared.confirmBuiltIn(reading.candidate.station, radio: radio,
                                                          now: now, trip: session.key)
            }
            if logging {
                StationLearningLog.shared.record(session: session, now: now, station: reading.candidate.station, marked: true)
            }
            if DiagnosticCollection.bluetooth.enabled, method != .learnedFingerprint, method != .provisionalFingerprint,
               let summary = learner.mark(reading.candidate.station, at: now, route: orderedStations, trip: session.key) {
                record("Bluetooth neighboring station evidence", detail: summary, at: now)
            }
            if let data = try? JSONEncoder().encode(marks) {
                UserDefaults.standard.set(data, forKey: "bluetoothStationMarks")
            } else {
                record("Bluetooth mark persistence failed", detail: reading.candidate.station, at: now,
                    rejection: "Could not encode Bluetooth marks")
            }
            record("Station marked by Bluetooth", detail: "\(reading.candidate.station); nearby signal detected; arrival not confirmed",
                at: now, observed: true, station: reading.candidate.station,
                peripheralID: radio, rssi: RSSI.intValue, matchMethod: method)
        } else if diagnostics.shouldLog("mark.\(result.rawValue).\(reading.candidate.station)", at: now) {
            record("Bluetooth reading ignored", detail: "\(reading.candidate.station); \(result.rawValue)", at: now,
                rejection: result.rawValue, station: reading.candidate.station,
                peripheralID: radio, rssi: RSSI.intValue, matchMethod: method)
        }
        let previous = lastLogged[reading.candidate.peripheralID]
        if previous == nil || now.timeIntervalSince(previous!) >= 15 {
            lastLogged[reading.candidate.peripheralID] = now
            record("Bluetooth station signal",
                detail: "\(reading.candidate.station); \(method?.rawValue ?? "unknown"); device \(radio); RSSI \(reading.rssi) dBm; \(reading.count) readings over \(Int(now.timeIntervalSince(reading.firstSeen))) sec; \(foreground ? "foreground" : "background"); proximity only, not arrival or departure",
                at: now, observed: true, station: reading.candidate.station,
                peripheralID: radio, rssi: RSSI.intValue, matchMethod: method)
        }
        refreshStatus(now: now)
    }

    private func monitorDelay() -> TimeInterval {
        let now = Date()
        guard !allowed, let fix = PhoneLocationPresentation.current(location, now: now),
              let session else { return 1 }
        // Location callbacks still reconcile immediately. Do not sleep past GPS expiry or departure.
        let untilDeparture = session.departure.timeIntervalSince(now)
        return max(1, min(5, PhoneLocationPresentation.maximumAge - now.timeIntervalSince(fix.timestamp),
                          untilDeparture > 0 ? untilDeparture : 5))
    }

    private func tick() {
        let now = Date()
        if let lastTickAt, now.timeIntervalSince(lastTickAt) > 10 {
            record("Bluetooth monitoring execution gap", detail: "\(Int(now.timeIntervalSince(lastTickAt))) sec between checks; suspension or scheduling delay possible, cause unconfirmed", at: now)
        }
        lastTickAt = now
        reconcile()
        if central?.isScanning == true {
            if DiagnosticCollection.bluetooth.enabled, let session {
                StationLearningLog.shared.record(session: session, now: now)
            }
            refreshStatus(now: now)
        }
    }

    private func refreshStatus(now: Date) {
        let current = evidence.current(at: now)
        if Set(current.map { $0.candidate.station }).count > 1 {
            setStatus("Multiple Bluetooth station signals nearby")
        } else if let reading = current.first {
            setStatus("Bluetooth detected: \(reading.candidate.station)")
        } else {
            setStatus(foreground ? "Listening for Bluetooth station signals" : "Listening for station signals in background")
        }
    }

    private func setStatus(_ value: String) {
        guard status != value else { return }
        status = value
        record("Bluetooth station test", detail: value, at: Date())
    }

    private func gateChanged(_ reason: String) {
        guard reason != lastGate else { return }
        lastGate = reason
        record("Bluetooth GPS handoff", detail: reason, at: Date())
    }

    private func ignored(reason: String, at date: Date, rssi: Int? = nil,
                         station: String? = nil, matchMethod: BluetoothStationEvidence.MatchMethod? = nil) {
        guard DiagnosticCollection.bluetooth.enabled else { return }
        diagnostics.received(outcome: reason, at: date)
        guard diagnostics.shouldLog("ignored.\(reason)", at: date) else { return }
        record("Bluetooth reading ignored", detail: "\(reason); repeated events counted, logged at most every 30 sec per reason", at: date,
            rejection: reason, station: station, rssi: rssi, matchMethod: matchMethod)
    }

    private func finishSummary(reason: String) {
        guard !summaryWritten, session != nil else { return }
        summaryWritten = true
        record("Bluetooth trip summary", detail: "\(reason); \(diagnostics.callbackCount) callbacks in this monitoring run; GPS/Bluetooth/undetected stations in evidence; undetected does not mean skipped; no inferred stops or departures",
            at: Date(), includeSummary: true)
    }

    private var authorizationDescription: String {
        switch CBCentralManager.authorization {
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .allowedAlways: return "allowedAlways"
        @unknown default: return "unknown"
        }
    }

    private var radioDescription: String {
        guard let central else { return "notCreated" }
        switch central.state {
        case .unknown: return "unknown"
        case .resetting: return "resetting"
        case .unsupported: return "unsupported"
        case .unauthorized: return "unauthorized"
        case .poweredOff: return "poweredOff"
        case .poweredOn: return "poweredOn"
        @unknown default: return "unknown"
        }
    }

    private func record(_ title: String, detail: @autoclosure () -> String, at date: Date, observed: Bool = false,
                        rejection: String? = nil, station: String? = nil, peripheralID: String? = nil,
                        rssi: Int? = nil, matchMethod: BluetoothStationEvidence.MatchMethod? = nil,
                        includeSummary: Bool = false, candidate: BluetoothCandidateSnapshot? = nil) {
        guard DiagnosticCollection.bluetooth.enabled else { return }
        var context = DiagnosticContext(component: "app.bluetooth.station-test", journeyID: session?.key,
            observationTimestamp: date, confidence: .unknown,
            decision: rejection != nil ? .rejected : observed ? .observed : .informational, rejectionReason: rejection)
        var bluetooth = BluetoothDiagnosticEvidence(monitoringID: diagnostics.monitoringID, scanID: scanID,
            foreground: foreground, authorization: authorizationDescription, radioState: radioDescription,
            scanning: central?.isScanning == true, locationUsable: PhoneLocationPresentation.current(location, now: date) != nil,
            locationTimestamp: location?.timestamp,
            locationAgeSeconds: location.flatMap { LocationDiagnosticEvidence.finite(date.timeIntervalSince($0.timestamp)) },
            locationAccuracyMeters: location.flatMap { LocationDiagnosticEvidence.finite($0.horizontalAccuracy) },
            matchMethod: matchMethod, station: station, peripheralID: peripheralID, rssiDBm: rssi,
            callbackCount: diagnostics.callbackCount, outcomeCounts: diagnostics.outcomeCounts, lastCallbackAt: diagnostics.lastCallbackAt)
        if includeSummary, let session {
            context.trackingSession = session
            let detected = marks?.stations(for: session.key) ?? []
            bluetooth.gpsDetectedStations = gpsDetectedStations.sorted()
            bluetooth.bluetoothDetectedStations = detected.sorted()
            bluetooth.undetectedStations = BluetoothTripDiagnostics.undetected(
                orderedStations: BluetoothStationTestPolicy.orderedStations(for: session), gps: gpsDetectedStations, bluetooth: detected)
        }
        context.bluetooth = bluetooth
        context.bluetooth?.candidate = candidate
        if candidate != nil { context.trackingSession = session }
        context.bluetooth?.lifecycle = lifecycle
        let snapshot = context
        let message = detail()
        SharedStorageExecutor.enqueue { ArrivalDiagnostics.record(title, detail: message, context: snapshot, bluetooth: true) }
    }
}
#else
// Keep callers inert without linking any Bluetooth APIs in the 1.4 binary.
@MainActor
final class BluetoothStationObserver: ObservableObject {
    static let shared = BluetoothStationObserver()
    let status = ""
    @Published private(set) var marks: BluetoothStationMarks? = nil
    func requestPermissionForTracking() {}
    func update(session: JourneyProgressSession?, foreground: Bool, location: CLLocation?, lifecycle: String? = nil) {}
    func updateGPSStations(_ stations: Set<String>, journeyID: String?) {}
}
#endif
