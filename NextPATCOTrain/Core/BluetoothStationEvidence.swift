import Foundation
import CoreLocation
import CryptoKit

enum BluetoothReleaseAvailability {
    static let isEnabled = true
}

enum BluetoothStationTestPolicy {
    // Presentation only. Two direct observations can bracket one missed underground
    // stop, but cannot establish arrival, dwell, departure time or a GPS anchor.
    static func bracketedStops(route: [String], sightings: [String: Date],
                               departure: Date, now: Date) -> Set<String> {
        guard route.count >= 3 else { return [] }
        var result = Set<String>()
        for i in 1..<(route.count - 1) {
            guard BluetoothStationEvidence.undergroundStations.contains(route[i]),
                  sightings[route[i]] == nil,
                  let before = sightings[route[i - 1]], let after = sightings[route[i + 1]],
                  before >= departure, after <= now,
                  (30...600).contains(after.timeIntervalSince(before)) else { continue }
            result.insert(route[i])
        }
        return result
    }
    static func orderedStations(for session: JourneyProgressSession) -> [String] {
        ([session.originName] + session.stops.map(\.name) + [session.destinationName]).reduce(into: []) {
            if !$0.contains($1) { $0.append($1) }
        }
    }
    static func shouldMonitor(foreground _: Bool, session: JourneyProgressSession?, now: Date) -> Bool {
        // Service-filtered background scanning does not require a visible screen.
        session?.isActive(at: now) == true && hasCandidates(session: session)
    }

    static func canScan(foreground: Bool, session: JourneyProgressSession?, location: CLLocation? = nil,
                        stations: [Station] = [], now: Date) -> Bool {
        guard shouldMonitor(foreground: foreground, session: session, now: now),
              let session else { return false }
        guard let fix = PhoneLocationPresentation.current(location, now: now) else { return true }
        return overlapsUndergroundStation(fix, session: session, stations: stations, now: now)
    }

    static func overlapsUndergroundStation(_ fix: CLLocation, session: JourneyProgressSession,
                                           stations: [Station], now: Date) -> Bool {
        guard now >= session.departure else { return false }
        let route = Set(orderedStations(for: session))
        return stations.contains {
            route.contains($0.name) && BluetoothStationEvidence.undergroundStations.contains($0.name)
                && fix.distance(from: $0.location) <= 300
        }
    }

    static func hasCandidates(session: JourneyProgressSession?) -> Bool {
        guard let session else { return false }
        let names = Set([session.originName, session.destinationName] + session.stops.map(\.name))
        return !names.isDisjoint(with: BluetoothStationEvidence.undergroundStations)
    }
}

// Kept separate from confirmed trip progress: a nearby radio is not proof of arrival.
struct BluetoothStationMarks: Codable, Equatable {
    enum Decision: String { case marked, alreadyMarked, wrongJourney, invalidReading, offRoute, behindProgress, outOfOrder }
    let sessionKey: String
    private(set) var stations: [String: Date] = [:]

    @discardableResult
    mutating func record(_ reading: BluetoothStationEvidence.Reading, sessionKey: String,
                         orderedStations: [String] = []) -> Decision {
        guard self.sessionKey == sessionKey else { return .wrongJourney }
        guard reading.count > 0 else { return .invalidReading }
        if !orderedStations.isEmpty {
            guard let index = orderedStations.firstIndex(of: reading.candidate.station) else { return .offRoute }
            let furthest = orderedStations.lastIndex(where: { stations[$0] != nil }) ?? -1
            guard index >= furthest else { return .behindProgress }
            guard stations.values.allSatisfy({ $0 <= reading.lastSeen }) else { return .outOfOrder }
        }
        if stations[reading.candidate.station] == nil {
            stations[reading.candidate.station] = reading.lastSeen
            return .marked
        }
        return .alreadyMarked
    }

    func stations(for sessionKey: String?) -> Set<String> {
        self.sessionKey == sessionKey ? Set(stations.keys) : []
    }
}

// Experimental signatures from Nov 30 / Dec 1, 2, 7, 8 surveys. Match the complete
// manufacturer payload, never its shared prefix, service UUID, or advertised name.
struct BluetoothStationEvidence {
    typealias MatchMethod = BluetoothDiagnosticEvidence.MatchMethod
    enum Decision: String, Codable {
        case matched, invalidRSSI, unknownDevice, unrecognizedFingerprint, conflictingFingerprint, offRoute, duplicateOrOutOfOrder
    }
    private(set) var lastDecision: Decision = .unknownDevice
    private(set) var lastMatchMethod: MatchMethod?
    private(set) var lastMatchedStation: String?
    static let westboundUnderground = ["Broadway", "City Hall", "Franklin Square",
        "8th and Market", "9/10th and Locust", "12/13th and Locust", "15/16th and Locust"]
    static let undergroundStations = Set(westboundUnderground)
    static var unsupportedStations: Set<String> {
        undergroundStations.subtracting(candidates.map(\.station))
    }
    struct Candidate: Equatable {
        let peripheralID: String
        let station: String
        let manufacturerDataBase64: String
    }
    static let candidates: [Candidate] = [
        .init(peripheralID: "B483FC1D-1D5D-8B1C-099C-DF02333EE3D6", station: "Franklin Square",
              manufacturerDataBase64: "LgEVSdO2ALYqRkwwTjdPMDNMWg=="),
        .init(peripheralID: "72627BC4-AB81-5C7C-298A-FBE1569EE9B0", station: "8th and Market",
              manufacturerDataBase64: "LgEVSc62ALYqRkwwUTJDMDExUQ=="),
        .init(peripheralID: "19D89091-48D2-ACC0-5B9B-B663F94817A5", station: "15/16th and Locust",
              manufacturerDataBase64: "LgEVSc62ALYqRkwwUTJDMDFDRQ=="),
        .init(peripheralID: "526CF4F9-2692-EA94-7EAD-0C0CC140CC9A", station: "City Hall",
              manufacturerDataBase64: "LgEVSc62ALYqRkwwUTJDMDA2NQ=="),
        .init(peripheralID: "02A5FB64-3327-2CCB-5108-61A152AD2C1F", station: "9/10th and Locust",
              manufacturerDataBase64: "LgEVSc62ALYqRkwwUTJDMDJKOA=="),
        .init(peripheralID: "12DB7BB0-2F72-DB1A-7C89-2973A5F20AE9", station: "12/13th and Locust",
              manufacturerDataBase64: "LgEVSc62ALYqRkwwUTJDMDNGQg=="),
        .init(peripheralID: "AA049138-A5FC-6531-E4D5-97199F225F76", station: "12/13th and Locust",
              manufacturerDataBase64: "LgEVSc62ALYqRkwwUTJCMEg5WQ=="),
        .init(peripheralID: "1498591B-1A10-08A1-2288-F6F6F726E399", station: "Broadway",
              manufacturerDataBase64: "LgEVSdO2ALYqRkwwTjdKMExIUw==")
    ]
    struct Reading: Equatable {
        let candidate: Candidate
        let firstSeen: Date
        let lastSeen: Date
        let count: Int
        let rssi: Int
    }
    private var readings: [String: Reading] = [:]
    private var matchedPeripherals: [String: Candidate] = [:]

    mutating func observe(peripheralID: String, rssi: Int, at now: Date,
                          routeStations: Set<String>, manufacturerData: Data? = nil) -> Reading? {
        lastMatchMethod = nil
        lastMatchedStation = nil
        guard (-127 ... 20).contains(rssi) else { lastDecision = .invalidRSSI; return nil }
        let registered = Self.candidates.first(where: { $0.peripheralID == peripheralID })
        let known = registered ?? matchedPeripherals[peripheralID]
        let candidate: Candidate
        if let manufacturerData {
            let matched = Self.candidates.first(where: {
                $0.manufacturerDataBase64 == manufacturerData.base64EncodedString()
            })
            guard let matched, known == nil || known == matched else {
                lastDecision = matched == nil ? .unrecognizedFingerprint : .conflictingFingerprint
                matchedPeripherals[peripheralID] = nil
                readings[peripheralID] = nil
                return nil
            }
            candidate = matched
            lastMatchMethod = .manufacturerFingerprint
        } else {
            guard let known else { lastDecision = .unknownDevice; return nil }
            candidate = known
            lastMatchMethod = registered == nil ? .sessionFingerprintAssociation : .peripheralID
        }
        lastMatchedStation = candidate.station
        guard routeStations.contains(candidate.station) else { lastDecision = .offRoute; return nil }
        // Some callbacks omit the scan-response payload. Keep an exact match only
        // for this scanning session, and never combine counts from different radios.
        matchedPeripherals[peripheralID] = candidate
        let previous = readings[peripheralID]
        // Ignore duplicate/out-of-order callbacks; gaps break a continuous sighting.
        if let previous, now.timeIntervalSince(previous.lastSeen) < 2 {
            lastDecision = .duplicateOrOutOfOrder
            return nil
        }
        let continuous = previous.map { now.timeIntervalSince($0.lastSeen) <= 6 } ?? false
        let reading = Reading(candidate: candidate,
            firstSeen: continuous ? previous!.firstSeen : now,
            lastSeen: now, count: continuous ? previous!.count + 1 : 1, rssi: rssi)
        readings[peripheralID] = reading
        lastDecision = .matched
        return reading
    }

    func current(at now: Date) -> [Reading] {
        readings.values.filter { (0 ... 10).contains(now.timeIntervalSince($0.lastSeen)) }
            .sorted { $0.candidate.station < $1.candidate.station }
    }
}

// Bounded, passive discovery evidence. Nothing here assigns a station or changes marks.
// Compare complete payloads only, never device names or phone-local identifiers.
// Derived from the retained log so clearing diagnostics also clears comparisons.
enum FranklinCoverage {
    typealias Event = SharedWidgetDiagnostics.Event

    static func reports(_ events: [Event]) -> [Event] {
        let groups = Dictionary(grouping: events.filter { $0.context?.bluetooth != nil },
                                by: { $0.context?.journeyID })
        var counts: [String: Int] = [:]
        var matches: [String: Int] = [:]
        var samples: [String: [String: Set<String>]] = [:]
        for (key, rows) in groups {
            guard let key else { continue }
            var marks: [String: Date] = [:]
            for row in rows where row.title == "Station marked by Bluetooth" {
                guard let name = row.context?.bluetooth?.station else { continue }
                let date = row.context?.observationTimestamp ?? row.date
                marks[name] = min(date, marks[name] ?? date)
            }
            guard let market = marks["8th and Market"], let city = marks["City Hall"],
                  (30...600).contains(abs(city.timeIntervalSince(market))) else { continue }
            let direction = market < city ? "Eastbound" : "Westbound"
            let window = min(market, city)...max(market, city)
            if let session = rows.compactMap({ $0.context?.trackingSession }).first,
               !session.stops.contains(where: { $0.name == "Franklin Square" }) { continue }
            counts[direction, default: 0] += 1
            if let mark = marks["Franklin Square"], window.contains(mark) {
                matches[direction, default: 0] += 1
            }
            for row in rows {
                guard let sample = row.context?.bluetooth?.candidate, window.contains(sample.lastSeen),
                      let payload = sample.manufacturerDataBase64, !payload.isEmpty,
                      !BluetoothStationEvidence.candidates.contains(where: { $0.manufacturerDataBase64 == payload })
                else { continue }
                samples[payload, default: [:]][direction, default: []].insert(key)
            }
        }
        guard let date = events.map(\.date).max() else { return [] }
        return counts.keys.sorted().map { direction in
            let other = direction == "Eastbound" ? "Westbound" : "Eastbound"
            let details = samples.keys.sorted().compactMap { payload -> String? in
                guard let trips = samples[payload]?[direction] else { return nil }
                let opposite = samples[payload]?[other]?.count ?? 0
                return "\(payload): \(trips.count) trip(s), opposite direction: \(opposite)"
            }
            let summary = "Direct Bluetooth marks: \(matches[direction, default: 0])/\(counts[direction, default: 0]) trips between 8th and Market and City Hall. Unverified corridor signals, not station matches:"
            return Event(id: UUID(), date: date, title: "Franklin Square · " + direction,
                         detail: ([summary] + (details.isEmpty ? ["None"] : details)).joined(separator: "\n"),
                         context: .init(component: "app.bluetooth.coverage", decision: .informational))
        }
    }
}

// Never train from timing, inferred passage, peripheral IDs or another learned radio.
struct UndergroundFingerprintLearner {
    private static let requiredPriorTrips = 2
    private(set) var matchMethod: BluetoothStationEvidence.MatchMethod?
    // Transient diagnostic labels only; never used as evidence.
    private(set) var outcome = ""
    private(set) var outcomeStation: String?
    private(set) var unanchoredBurst: (hash: String, start: Date)?
    private(set) var quarantineDiscovery = false
    enum Direction: String, Codable { case eastbound, westbound }

    static func direction(for route: [String]) -> Direction? {
        let line = BluetoothStationEvidence.westboundUnderground
        let positions = route.compactMap { line.firstIndex(of: $0) }
        if positions.count == 1, positions.first == 0, route.count > 1 {
            if route.first == line.first { return .eastbound }
            if route.last == line.first { return .westbound }
        }
        guard positions.count > 1 else { return nil }
        if zip(positions, positions.dropFirst()).allSatisfy({ $0 < $1 }) { return .westbound }
        if zip(positions, positions.dropFirst()).allSatisfy({ $0 > $1 }) { return .eastbound }
        return nil
    }

    // Only direct, ordered baseline marks can bound an unassigned signal.
    // These summaries are never read by the voting or detection path.
    private var lastMark: (station: String, date: Date)?
    private var samples: [String: Int] = [:]
    mutating func mark(_ station: String, at date: Date, route: [String], trip: String) -> String? {
        guard let direction = Self.direction(for: route),
              !trip.isEmpty, BluetoothStationEvidence.undergroundStations.contains(station) else { return nil }
        prepare(trip: trip, direction: direction)
        defer { lastMark = (station, date); samples.removeAll() }
        guard let lastMark, (30...600).contains(date.timeIntervalSince(lastMark.date)),
              let first = route.firstIndex(of: lastMark.station),
              let last = route.firstIndex(of: station), last == first + 2,
              BluetoothStationEvidence.undergroundStations.contains(route[first + 1]),
              !samples.isEmpty else { return nil }
        let signals = samples.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value) dBm" }
        return "\(direction.rawValue) · \(route[first + 1]) between \(lastMark.station) and \(station); unverified, no votes: " + signals.joined(separator: ", ")
    }

    private struct Vote: Codable {
        let trip: String
        let date: Date
        // Legacy votes have no direction and cannot grant trust in either direction.
        var direction: Direction?
    }
    private struct Record: Codable {
        let station: String
        var votes: [Vote] = []
        var conflict: Date?
    }
    private struct Burst {
        let radio: String
        let start: Date
        var last: Date
        var count = 1
        var anchor: String?
    }
    private static let key = "undergroundFingerprintVotes.v1"
    private static let lifetime: TimeInterval = 30 * 86400
    private let defaults: UserDefaults
    private var records: [String: Record]
    private var bursts: [String: Burst] = [:]
    private var anchors: [String: (radio: String, date: Date)] = [:]
    private var scanTrip: String?
    private var scanDirection: Direction?
    private(set) var event: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        records = defaults.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode([String: Record].self, from: $0)
        } ?? [:]
    }

    mutating func resetScan() {
        matchMethod = nil
        scanTrip = nil
        scanDirection = nil
        samples.removeAll()
        lastMark = nil
        bursts.removeAll()
        anchors.removeAll()
    }

    static func surveyedFormat(_ payload: Data) -> Bool {
        payload.count == 19 && payload.starts(with: [0x2e, 0x01, 0x15, 0x49])
    }

    static func digest(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }

    private mutating func prepare(trip: String, direction: Direction) {
        if scanTrip != trip || scanDirection != direction {
            resetScan()
            scanTrip = trip
            scanDirection = direction
        }
    }

    mutating func observe(payload: Data, radio: String, rssi: Int, at now: Date, trip: String, direction: Direction,
                          route: Set<String>, location: CLLocation?, stations: [Station],
                          bracketStation: String? = nil, collectBurst: Bool = false) -> BluetoothStationEvidence.Reading? {
        unanchoredBurst = nil
        quarantineDiscovery = false
        event = nil
        matchMethod = nil
        outcome = "Outside underground route"
        outcomeStation = nil
        prepare(trip: trip, direction: direction)
        guard !trip.isEmpty, !route.isDisjoint(with: BluetoothStationEvidence.undergroundStations) else { return nil }
        let encoded = payload.base64EncodedString()
        let baseline = BluetoothStationEvidence.candidates
        if let known = baseline.first(where: { $0.manufacturerDataBase64 == encoded }) {
            outcomeStation = known.station
            outcome = "Built-in signal, weak or conflicting"
            if (-75 ... -1).contains(rssi),
               !baseline.contains(where: { $0.peripheralID == radio && $0 != known }) {
                outcome = "Built-in anchor"
                anchors[known.station] = (radio, now)
            }
            return nil
        }
        // Only accept the surveyed manufacturer family, never a prefix as identity.
        guard Self.surveyedFormat(payload) else {
            outcome = "Unsupported format"
            return nil
        }
        guard !baseline.contains(where: { $0.peripheralID == radio }) else {
            outcome = "Known radio, different signal"
            return nil
        }
        outcome = ""
        let key = Self.digest(payload)
        let id = String(key.prefix(12))
        if (-127 ... -1).contains(rssi), let lastMark, (0...600).contains(now.timeIntervalSince(lastMark.date)),
           samples.count < 32 || samples[id] != nil {
            samples[id] = max(samples[id] ?? -127, rssi)
        }
        let prefix = "\(direction.rawValue) · \(id): "
        guard (-75 ... -1).contains(rssi) else {
            bursts[key] = nil
            outcome = "Weak or invalid signal"
            event = prefix + "weak or invalid signal; no vote"
            return nil
        }
        let underground = BluetoothStationEvidence.undergroundStations
        let recent = anchors.filter { (0...8).contains(now.timeIntervalSince($0.value.date)) }
        guard !recent.values.contains(where: { $0.radio == radio }) else {
            outcome = "Same radio as anchor"
            bursts[key] = nil; return nil
        }
        var nearby = Set(recent.keys)
        let precise = location.flatMap { fix -> CLLocation? in
            guard LocationGuidancePolicy.isUsable(fix, maxAge: 5, now: now),
                  fix.horizontalAccuracy <= LocationThresholds.Stop.preciseAccuracy else { return nil }
            return fix
        }
        if let fix = precise {
            let close = stations.filter {
                underground.contains($0.name) && LocationGuidancePolicy.isAtStation(fix, station: $0.location, now: now)
                    && fix.distance(from: $0.location) + fix.horizontalAccuracy <= 75
            }
            guard close.count == 1, let station = close.first,
                  fix.speed <= LocationThresholds.Stop.maximumSpeed,
                  fix.speed >= 0 || fix.horizontalAccuracy <= LocationThresholds.Stop.missingSpeedAccuracy
            else { outcome = "GPS not conclusive"; bursts[key] = nil; event = prefix + "GPS does not confirm a unique stopped location"; return nil }
            nearby.insert(station.name)
        }
        guard nearby.count <= 1 else { outcome = "Ambiguous anchors"; bursts[key] = nil; event = prefix + "ambiguous anchors"; return nil }
        let anchor = nearby.first
        var record = records[key]
        if let conflict = record?.conflict, now.timeIntervalSince(conflict) < Self.lifetime {
            quarantineDiscovery = true
            outcome = "Quarantined"
            event = prefix + "quarantined"
            return nil
        }
        record?.votes.removeAll { !(0..<Self.lifetime).contains(now.timeIntervalSince($0.date)) }
        if record?.votes.isEmpty == true { record = nil }
        if let promoted = bracketStation, let known = anchor ?? record?.station, promoted != known {
            quarantineDiscovery = true
            bursts[key] = nil
            outcome = "Station conflict"
            event = prefix + "Conflicting promoted station"
            return nil
        }
        if let station = record?.station, let anchor, station != anchor {
            quarantineDiscovery = true
            save(Record(station: station, conflict: now), key: key, now: now)
            bursts[key] = nil
            outcome = "Station conflict"
            event = prefix + "Quarantined conflicting signal: \(station) / \(anchor)"
            return nil
        }
        let target = anchor ?? record?.station ?? bracketStation
        guard target.map({ underground.contains($0) && route.contains($0) }) ?? collectBurst else {
            outcome = "No eligible station anchor"; bursts[key] = nil; event = prefix + "no eligible station anchor"; return nil
        }
        outcomeStation = target
        outcome = "Waiting for repeated readings"
        event = prefix + "\(target ?? "Unassigned"): waiting for repeated readings"
        bursts = bursts.filter { (0...6).contains(now.timeIntervalSince($0.value.last)) }
        guard var burst = bursts[key], burst.radio == radio, burst.anchor == anchor else {
            if bursts.count < 64 { bursts[key] = Burst(radio: radio, start: now, last: now, anchor: anchor) }
            return nil
        }
        guard now.timeIntervalSince(burst.last) >= 2 else { return nil }
        burst.last = now
        burst.count += 1
        bursts[key] = burst
        guard burst.count >= 3, now.timeIntervalSince(burst.start) >= 6 else { return nil }

        // A full burst alone never identifies a stop. Only completed prior
        // journeys can supply a bracket promotion, never the current ride.
        if collectBurst && anchor == nil {
            unanchoredBurst = (key, burst.start)
        }
        guard let station = target else {
            outcome = "Awaiting neighboring stations"
            return nil
        }
        var history = record ?? Record(station: station)
        let journey = Self.digest(Data(trip.utf8))
        let prior = history.votes.filter { $0.direction == direction && $0.trip != journey }
        let tripCount = Set(prior.map(\.trip)).count
        let trusted = tripCount >= Self.requiredPriorTrips
        // A second ride can assist only while the same independent anchor is present.
        // Count trust before adding this ride so it cannot validate itself.
        let qualifies = anchor != nil && !history.votes.contains(where: {
            $0.trip == journey || PATCOClock.calendar.isDate($0.date, inSameDayAs: now)
                || abs(now.timeIntervalSince($0.date)) < 12 * 3600
        })
        if qualifies {
            history.votes.append(Vote(trip: journey, date: now, direction: direction))
            save(history, key: key, now: now)
        }
        if trusted || bracketStation == station {
            outcome = trusted ? "Trusted match" : "Trusted neighboring-station match"
            matchMethod = .learnedFingerprint
            event = prefix + "\(station): " + (trusted ? "trusted match; \(tripCount) prior trips" : "two independent neighboring-station trips")
        } else if tripCount == 1 && qualifies {
            outcome = "Provisional match"
            matchMethod = .provisionalFingerprint
            event = prefix + "\(station): provisional match; independently confirmed on second trip"
        } else {
            outcome = qualifies ? "First qualifying trip" : (anchor == nil ? "Missing anchor" : "Not an independent day")
            event = prefix + "\(station): " + (qualifies
                ? "provisional candidate; corroborated days: 1"
                : "\(tripCount)/\(Self.requiredPriorTrips) prior trips; " +
                  (anchor == nil ? "missing anchor" : "not an independent day"))
            return nil
        }
        return .init(candidate: .init(peripheralID: radio, station: station,
            manufacturerDataBase64: encoded), firstSeen: burst.start, lastSeen: now, count: burst.count, rssi: rssi)
    }

    struct Export: Encodable {
        struct Signal: Encodable {
            let station: String
            let direction: String
            let sha256Base64: String
            let qualifyingTrips: Int
            let lastQualifyingTrip: Date?
            let conflict: Date?
            let status: String
        }
        let version = 1
        let generatedAt: Date
        let fingerprintCount: Int
        let signals: [Signal]
    }

    // Snapshot only. Never prune or write back when reviewing the learning history.
    static func exportSnapshot(now: Date = Date(), defaults: UserDefaults = .standard) throws -> Export {
        let data = defaults.data(forKey: key)
        let stored = try data.map { try JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
        var signals: [Export.Signal] = []
        for (hash, record) in stored {
            let groups = Dictionary(grouping: record.votes) { $0.direction?.rawValue ?? "unknown" }
            for direction in groups.isEmpty ? ["unknown"] : groups.keys.sorted() {
                let votes = groups[direction] ?? []
                let current = votes.filter { (0..<lifetime).contains(now.timeIntervalSince($0.date)) }
                let count = Set(current.map(\.trip)).count
                let status: String
                if let conflict = record.conflict, now.timeIntervalSince(conflict) < lifetime {
                    status = "Quarantined"
                } else if count == 0 {
                    status = "Expired"
                } else if direction == "unknown" || !BluetoothStationEvidence.undergroundStations.contains(record.station) {
                    status = "Ineligible"
                } else {
                    status = count >= requiredPriorTrips ? "Trusted for future trips" : "Provisional"
                }
                signals.append(.init(station: record.station, direction: direction, sha256Base64: hash,
                                     qualifyingTrips: count, lastQualifyingTrip: votes.map(\.date).max(),
                                     conflict: record.conflict, status: status))
            }
        }
        signals.sort { ($0.station, $0.direction, $0.sha256Base64) < ($1.station, $1.direction, $1.sha256Base64) }
        return Export(generatedAt: now, fingerprintCount: stored.count, signals: signals)
    }

    private mutating func save(_ record: Record, key: String, now: Date) {
        records = records.filter { _, value in
            guard let date = value.conflict ?? value.votes.last?.date else { return false }
            return now.timeIntervalSince(date) < Self.lifetime
        }
        guard records[key] != nil || records.count < 128 else { return }
        records[key] = record
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.key) }
    }
}

struct BluetoothCandidateCollector {
    private var samples: [String: BluetoothCandidateSnapshot] = [:]
    private var emitted: [String: Date] = [:]

    mutating func observe(id: String, name: String?, services: [String], manufacturerData: Data?,
                         rssi: Int, at date: Date) -> BluetoothCandidateSnapshot? {
        guard (-127...20).contains(rssi) else { return nil }
        let device = SurveyDeviceSnapshot(id: id, fields: ["advertisedName": name ?? ""], at: date)
        guard !device.isExcluded(phonesAndTablets: true, accessories: true) else { return nil }
        guard samples[id] != nil || samples.count < 256 else { return nil }
        let payload = manufacturerData.flatMap { $0.count <= 512 ? $0.base64EncodedString() : nil }
        let boundedName = name.map { String($0.prefix(80)) }
        let boundedServices = Array(Set(services).sorted().prefix(32))
        let previous = samples[id]
        if let previous, date < previous.lastSeen { return nil }
        let changed = previous?.manufacturerDataBase64 != payload || previous?.services != boundedServices || previous?.advertisedName != boundedName
        let sample = BluetoothCandidateSnapshot(peripheralID: id, advertisedName: boundedName,
            services: boundedServices, manufacturerDataBase64: payload,
            firstSeen: previous?.firstSeen ?? date, lastSeen: date, count: (previous?.count ?? 0) + 1,
            rssiDBm: rssi, strongestRSSI: max(previous?.strongestRSSI ?? rssi, rssi))
        samples[id] = sample
        guard emitted[id] == nil || date.timeIntervalSince(emitted[id]!) >= 30 ||
                (changed && date.timeIntervalSince(emitted[id]!) >= 5) else { return nil }
        emitted[id] = date
        return sample
    }
}

// Counts cover this observer run, not unseen packets or execution while suspended.
struct BluetoothTripDiagnostics {
    let monitoringID = UUID().uuidString
    private(set) var callbackCount = 0
    private(set) var outcomeCounts: [String: Int] = [:]
    private(set) var lastCallbackAt: Date?
    private var lastLogged: [String: Date] = [:]

    mutating func received(outcome: String, at date: Date) {
        callbackCount += 1
        outcomeCounts[outcome, default: 0] += 1
        lastCallbackAt = date
    }

    mutating func shouldLog(_ key: String, at date: Date, interval: TimeInterval = 30) -> Bool {
        if let previous = lastLogged[key], (0..<interval).contains(date.timeIntervalSince(previous)) { return false }
        lastLogged[key] = date
        return true
    }

    static func undetected(orderedStations: [String], gps: Set<String>, bluetooth: Set<String>) -> [String] {
        orderedStations.filter { !gps.contains($0) && !bluetooth.contains($0) }
    }
}
