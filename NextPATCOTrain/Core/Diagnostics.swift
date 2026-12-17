import Combine
import CoreLocation
import Foundation
import Darwin

struct BluetoothDiagnosticEvidence: Codable, Equatable {
    var candidate: BluetoothCandidateSnapshot? = nil
    enum MatchMethod: String, Codable { case peripheralID, manufacturerFingerprint, sessionFingerprintAssociation, provisionalFingerprint, learnedFingerprint }
    var monitoringID: String
    var scanID: String?
    var foreground: Bool
    var authorization: String
    var radioState: String
    var scanning: Bool
    var locationUsable: Bool
    var locationTimestamp: Date?
    var locationAgeSeconds: Double?
    var locationAccuracyMeters: Double?
    var matchMethod: MatchMethod?
    var station: String?
    var peripheralID: String?
    var rssiDBm: Int?
    var callbackCount: Int
    var outcomeCounts: [String: Int]
    var lastCallbackAt: Date?
    var gpsDetectedStations: [String] = []
    var bluetoothDetectedStations: [String] = []
    var undetectedStations: [String] = []
    var lifecycle: String?
}

struct BluetoothCandidateSnapshot: Codable, Equatable {
    let peripheralID: String
    let advertisedName: String?
    let services: [String]
    let manufacturerDataBase64: String?
    let firstSeen: Date
    var lastSeen: Date
    var count: Int
    var rssiDBm: Int
    var strongestRSSI: Int
}

struct DiagnosticContext: Codable, Equatable {
    enum Confidence: String, Codable { case precise, estimated, unknown }
    enum Decision: String, Codable { case informational, observed, accepted, pending, rejected, committed }

    var schemaVersion = 1
    let component: String
    let journeyID: String?
    let routeRevision: Int?
    let observationTimestamp: Date?
    let confidence: Confidence
    let decision: Decision
    let rejectionReason: String?
    var appVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    var appBuild: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    var osVersion: String? = ProcessInfo.processInfo.operatingSystemVersionString
    var location: LocationDiagnosticEvidence?
    var trip: TripDiagnosticEvidence?
    var trackingSession: JourneyProgressSession?
    var bluetooth: BluetoothDiagnosticEvidence?

    init(component: String, journeyID: String? = nil, routeRevision: Int? = nil,
         observationTimestamp: Date? = nil, confidence: Confidence = .unknown,
         decision: Decision, rejectionReason: String? = nil) {
        self.component = component
        self.journeyID = journeyID
        self.routeRevision = routeRevision
        self.observationTimestamp = observationTimestamp
        self.confidence = confidence
        self.decision = decision
        self.rejectionReason = rejectionReason
    }

    /// Supply the route being evaluated; never reread it while holding the route lock.
    static func arrival(component: String, route: SharedRouteCoordinator.Route?,
                        location: CLLocation, gate: DestinationArrivalGate?) -> Self {
        .init(component: component, journeyID: route?.journey?.key, routeRevision: route?.revision,
              observationTimestamp: location.timestamp,
              confidence: gate?.confirmed == true ? (gate?.usedNearestStationFallback == true ? .estimated : .precise) : .unknown,
              decision: gate?.confirmed == true ? .accepted : .pending,
              rejectionReason: gate?.confirmed == true ? nil : (gate?.lastDecision ?? "Arrival check unavailable"))
    }

    static func tripReading(_ location: CLLocation, stations: [Station], geometry: PATCOTrackGeometry?,
                            session: JourneyProgressSession, revision: Int?, now: Date,
                            scheduled: [String: Date], before: TripLocationProgress.DiagnosticState,
                            after: TripLocationProgress.DiagnosticState,
                            persistence: TripDiagnosticEvidence.Persistence) -> Self {
        let reason: String?
        if persistence == .failed { reason = "Progress write failed or journey changed; evaluated state not published" }
        else if !CLLocationCoordinate2DIsValid(location.coordinate) { reason = "Invalid coordinate" }
        else if now < session.departure { reason = "Trip has not departed" }
        else if location.timestamp < session.departure { reason = "Reading predates trip departure" }
        else if let last = before.lastReadingAt, location.timestamp <= last {
            reason = location.timestamp == last ? "Duplicate location reading" : "Out-of-order location reading"
        } else if !(0...15).contains(now.timeIntervalSince(location.timestamp)) {
            reason = "Reading stale or future-dated"
        } else if !CurrentStationEvidence.isPresenceReading(location, now: now)
                    && (!location.horizontalAccuracy.isFinite
                        || !LocationThresholds.Underground.arrivalAccuracyRange.contains(location.horizontalAccuracy)) {
            reason = "Accuracy outside station and underground ranges"
        } else { reason = nil }
        let precise = CurrentStationEvidence.isPresenceReading(location, now: now)
            && (after.detectedStationIDs != before.detectedStationIDs
            || (after.arrivalAnchorAt != before.arrivalAnchorAt
                && after.arrivalAnchorStationID.map { after.detectedStationIDs.contains($0) } == true))
        let estimated = after.inferredStationIDs != before.inferredStationIDs
            || after.arrivalAnchorAt != before.arrivalAnchorAt
        var result = Self(component: "app.trip", journeyID: session.key, routeRevision: revision,
            observationTimestamp: location.timestamp,
            confidence: reason != nil ? .unknown : precise ? .precise : estimated ? .estimated : .unknown,
            decision: reason != nil ? .rejected : precise || estimated ? .accepted : .observed,
            rejectionReason: reason)
        let evidence = LocationDiagnosticEvidence(location, stations: stations, geometry: geometry, now: now)
        result.location = evidence
        result.trip = .init(orderedStationIDs: stations.map(\.id), scheduledArrivals: scheduled,
            before: before, after: after, persistence: persistence,
            readingGapSeconds: before.lastReadingAt.flatMap { LocationDiagnosticEvidence.finite(location.timestamp.timeIntervalSince($0)) },
            candidateGapSeconds: before.candidateLastAt.flatMap { LocationDiagnosticEvidence.finite(location.timestamp.timeIntervalSince($0)) },
            passageGapSeconds: before.passageAt.flatMap { LocationDiagnosticEvidence.finite(location.timestamp.timeIntervalSince($0)) },
            passageAdvanceMeters: before.passageAlongMeters.flatMap { previous in
                evidence.trackAlongMeters.flatMap { LocationDiagnosticEvidence.finite($0 - previous) }
            })
        return result
    }
}

struct LocationDiagnosticEvidence: Codable, Equatable {
    let latitude: Double?
    let longitude: Double?
    let timestamp: Date
    let evaluatedAt: Date
    let ageSeconds: Double?
    let horizontalAccuracyMeters: Double?
    let speedMetersPerSecond: Double?
    let speedAccuracyMetersPerSecond: Double?
    let courseDegrees: Double?
    let courseAccuracyDegrees: Double?
    let nearestStations: [StationDistance]
    let trackAlongMeters: Double?
    let trackOffsetMeters: Double?

    struct StationDistance: Codable, Equatable {
        let id: String
        let name: String
        let distanceMeters: Double
        let bearingToStationDegrees: Double?
    }

    static func finite(_ value: Double) -> Double? { value.isFinite ? value : nil }
    static func nonnegative(_ value: Double) -> Double? { value.isFinite && value >= 0 ? value : nil }

    // Geographic bearing toward the station is separate from Core Location's
    // reported direction of travel. Neither is a compass-heading measurement.
    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double? {
        guard CLLocationCoordinate2DIsValid(a), CLLocationCoordinate2DIsValid(b),
              a.latitude != b.latitude || a.longitude != b.longitude else { return nil }
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let delta = (b.longitude - a.longitude) * .pi / 180
        let angle = atan2(sin(delta) * cos(lat2),
            cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(delta)) * 180 / .pi
        return (angle + 360).truncatingRemainder(dividingBy: 360)
    }

    init(_ location: CLLocation, stations: [Station], geometry: PATCOTrackGeometry?, now: Date) {
        let valid = CLLocationCoordinate2DIsValid(location.coordinate)
        latitude = valid ? location.coordinate.latitude : nil
        longitude = valid ? location.coordinate.longitude : nil
        timestamp = location.timestamp
        evaluatedAt = now
        ageSeconds = Self.finite(now.timeIntervalSince(location.timestamp))
        horizontalAccuracyMeters = Self.nonnegative(location.horizontalAccuracy)
        speedMetersPerSecond = Self.nonnegative(location.speed)
        speedAccuracyMetersPerSecond = Self.nonnegative(location.speedAccuracy)
        courseDegrees = (0..<360).contains(location.course) ? location.course : nil
        courseAccuracyDegrees = Self.nonnegative(location.courseAccuracy)
        nearestStations = valid ? stations.compactMap { station -> StationDistance? in
            guard CLLocationCoordinate2DIsValid(station.coordinate),
                  let distance = Self.nonnegative(location.distance(from: station.location)) else { return nil }
            return .init(id: station.id, name: station.name, distanceMeters: distance,
                         bearingToStationDegrees: Self.bearing(from: location.coordinate, to: station.coordinate))
        }.sorted { $0.distanceMeters < $1.distanceMeters }.prefix(3).map { $0 } : []
        let route = stations.first.flatMap { first in
            stations.last.flatMap { geometry?.route(from: first.location, to: $0.location) }
        } ?? []
        let projection = valid ? PATCOTrackGeometry.projection(of: location, onto: route) : nil
        trackAlongMeters = projection.flatMap { Self.finite($0.along) }
        trackOffsetMeters = projection.flatMap { Self.finite($0.offset) }
    }
}

struct TripDiagnosticEvidence: Codable, Equatable {
    enum Persistence: String, Codable { case unchanged, memoryOnly, committed, failed }
    let orderedStationIDs: [String]
    let scheduledArrivals: [String: Date]
    let before: TripLocationProgress.DiagnosticState
    let after: TripLocationProgress.DiagnosticState
    let persistence: Persistence
    let readingGapSeconds: Double?
    let candidateGapSeconds: Double?
    let passageGapSeconds: Double?
    let passageAdvanceMeters: Double?
}

enum DiagnosticCollection: String, CaseIterable {
    case arrivals, bluetooth, widget, health, snapshots, indicator
    // UserDefaults supports concurrent reads and writes from the logging queues.
    nonisolated(unsafe) static let store = UserDefaults(suiteName: "group.com.rhome.patconext") ?? .standard
    var key: String { "diagnostics.collection." + rawValue }
    var enabled: Bool { enabled(in: Self.store) }
    func enabled(in defaults: UserDefaults) -> Bool { defaults.bool(forKey: key) }
}

enum SharedDiagnosticState {
    enum Surface: String, Codable, CaseIterable {
        case app = "App"
        case homeScreen = "Home Screen widget"
        case lockScreen = "Lock Screen widget"
    }

    struct Snapshot: Codable {
        let routeTitle: String
        let revision: Int?
        let recordedAt: Date
        let nextRequestedAt: Date?
        let locationTimestamp: Date?
        let accuracyMeters: Double?
        let travelEstimateSource: String?
        let appliedSpecialSchedules: [String]?
    }

    private static var defaults: UserDefaults { UserDefaults(suiteName: "group.com.rhome.patconext") ?? .standard }

    static func snapshot(for surface: Surface, defaults storage: UserDefaults? = nil) -> Snapshot? {
        guard let data = (storage ?? defaults).data(forKey: key(surface)) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    static func record(_ surface: Surface, origin: Station?, destination: Station?, revision: Int?,
                       at date: Date = Date(), nextRequestedAt: Date? = nil,
                       location: CLLocation? = nil, travelEstimateSource: String? = nil,
                       appliedSpecialSchedules: [String] = [],
                       defaults storage: UserDefaults? = nil) {
        guard DiagnosticCollection.snapshots.enabled(in: storage ?? DiagnosticCollection.store) else { return }
        let title = "\(origin?.name ?? "Unknown") to \(destination?.name ?? "Unknown")"
        if surface == .app, let previous = snapshot(for: surface, defaults: storage),
           previous.routeTitle == title, previous.revision == revision,
           previous.appliedSpecialSchedules == appliedSpecialSchedules,
           date.timeIntervalSince(previous.recordedAt) < 30 { return }
        let snapshot = Snapshot(routeTitle: title, revision: revision, recordedAt: date,
                                nextRequestedAt: nextRequestedAt, locationTimestamp: location?.timestamp,
                                accuracyMeters: location?.horizontalAccuracy, travelEstimateSource: travelEstimateSource,
                                appliedSpecialSchedules: appliedSpecialSchedules)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        (storage ?? defaults).set(data, forKey: key(surface))
    }

    static func clear() {
        for surface in Surface.allCases { defaults.removeObject(forKey: key(surface)) }
    }
    private static func key(_ surface: Surface) -> String { "diagnosticSnapshot.\(surface.rawValue)" }
}

enum ArrivalDiagnostics {
    private static let key = "arrivalDiagnosticEvents"
    private static let lock = NSLock()

    static var events: [SharedWidgetDiagnostics.Event] {
        lock.lock()
        defer { lock.unlock() }
        return load()
    }

    static func record(_ title: String, detail: @autoclosure () -> String,
                       context: @autoclosure () -> DiagnosticContext? = nil,
                       bluetooth: Bool = false) {
        guard (bluetooth ? DiagnosticCollection.bluetooth : .arrivals).enabled else { return }
        let message = detail()
        let evidence = context()
        lock.lock()
        defer { lock.unlock() }
        let recent = load()
        let event = SharedWidgetDiagnostics.Event(id: UUID(), date: Date(), title: title, detail: message,
            context: evidence ?? .init(component: "app.diagnostics", decision: .informational))
        guard let retained = ArrivalLogRetention.inserting(event, into: recent) else { return }
        if let data = try? JSONEncoder().encode(retained) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: key)
    }

    private static func load() -> [SharedWidgetDiagnostics.Event] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SharedWidgetDiagnostics.Event].self, from: data)) ?? []
    }
}

enum ArrivalLogRetention {
    static func isBluetoothSample(_ event: SharedWidgetDiagnostics.Event) -> Bool {
        event.title == "Bluetooth station signal" || event.title == "Bluetooth reading ignored" || event.title == "Bluetooth candidate observed"
    }
    static func isTripEvidence(_ event: SharedWidgetDiagnostics.Event) -> Bool {
        event.title == "Trip location evidence"
    }
    static func isSample(_ event: SharedWidgetDiagnostics.Event) -> Bool {
        event.title == "Location reading" || event.title == "Destination arrival pending"
            || (event.title == "Arrival decision" && event.context?.decision == .pending)
    }

    static func inserting(_ event: SharedWidgetDiagnostics.Event,
                          into events: [SharedWidgetDiagnostics.Event]) -> [SharedWidgetDiagnostics.Event]? {
        if isTripEvidence(event), let previous = events.first(where: {
            isTripEvidence($0) && $0.context?.journeyID == event.context?.journeyID
        }) {
            let sameDecision = previous.context?.decision == event.context?.decision
                && previous.context?.rejectionReason == event.context?.rejectionReason
            let sameProgress = previous.context?.trip?.after.lastStationIndex == event.context?.trip?.after.lastStationIndex
                && previous.context?.trip?.after.detectedStationIDs == event.context?.trip?.after.detectedStationIDs
                && previous.context?.trip?.after.inferredStationIDs == event.context?.trip?.after.inferredStationIDs
                && previous.context?.trip?.after.observedDepartureTimes == event.context?.trip?.after.observedDepartureTimes
            if sameDecision, previous.context?.routeRevision == event.context?.routeRevision {
                if previous.context?.observationTimestamp == event.context?.observationTimestamp { return nil }
                // Preserve every distinct coarse fix, including sub-five-second
                // votes. Only unchanged precise GPS chatter is sampled.
                if let accuracy = event.context?.location?.horizontalAccuracyMeters,
                   let priorAccuracy = previous.context?.location?.horizontalAccuracyMeters,
                   accuracy <= 50, priorAccuracy <= 50, sameProgress,
                   (0..<15).contains(event.date.timeIntervalSince(previous.date)) { return nil }
            }
        }
        if isSample(event), let previous = events.first(where: {
            $0.title == event.title && $0.context?.journeyID == event.context?.journeyID
        }), previous.context?.routeRevision == event.context?.routeRevision,
            previous.context?.rejectionReason == event.context?.rejectionReason,
            (0..<15).contains(event.date.timeIntervalSince(previous.date)) {
            return nil
        }
        // Reserve space for transitions so per-second GPS noise cannot evict a trip's history.
        var samples = 0
        var transitions = 0
        var tripReadings = 0
        var bluetoothReadings = 0
        return ([event] + events).filter {
            if isBluetoothSample($0) { bluetoothReadings += 1; return bluetoothReadings <= 200 }
            if isTripEvidence($0) { tripReadings += 1; return tripReadings <= 1000 }
            if isSample($0) { samples += 1; return samples <= 100 }
            transitions += 1
            return transitions <= 400
        }
    }
}

// A preparation can outlive its detailed diagnostic events. Keep only timings
// and outcomes here, never coordinates, routes or station names.
final class WidgetRefreshHealth: @unchecked Sendable {
    static let indicatorKey = DiagnosticCollection.indicator.key
    enum Activity: String, Codable, Sendable {
        case foreground = "App opened"
        case reload = "App reload request"
        case widget = "Widget reload request"
        case reversal = "Route reversal"
        case scheduleStart = "Schedule transfer started"
        case scheduleProgress = "Schedule transfer progress"
        case scheduleResult = "Schedule transfer result"
    }

    enum Trigger: String, CaseIterable {
        case automatic = "Likely automatic"
        case app = "Likely app-triggered"
        case manual = "Likely manual"
        case widget = "Likely widget-triggered"
        case overlap = "Overlapping triggers"
        case unknown = "Unknown"
    }

    static func recordActivity(_ activity: Activity, reason: String? = nil, observed: Date? = nil,
                               transfer: UUID? = nil, dates: [Date] = [], failed: [Date] = [],
                               superseded: [Date] = []) {
        guard DiagnosticCollection.health.enabled, !InstalledWidgets.current.isEmpty else { return }
        var event = Run(id: UUID(), start: Date(), kind: activity.rawValue)
        event.build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        event.activity = activity
        event.observed = observed
        event.transfer = transfer
        event.transferDates = dates.isEmpty ? nil : dates
        event.transferFailures = failed.isEmpty ? nil : failed
        event.transferSuperseded = superseded.isEmpty ? nil : superseded
        event.source = reason
        SharedStorageExecutor.enqueue { [event] in store(event) }
    }

    static func recordReload(_ reason: String) {
        recordActivity(Bundle.main.bundleURL.pathExtension == "appex" ? .widget : .reload, reason: reason)
    }
    struct Run: Codable, Identifiable, Sendable {
        let id: UUID
        let start: Date
        let kind: String
        var finished: Date?
        var gps = "Not requested"
        var maps: [String] = []
        var source: String?
        var estimateTime: Date?
        var speed: Double?
        var stationaryReason: String?
        var displayExpiry: Date?
        var build: String?
        var activity: Activity?
        var observed: Date?
        var transfer: UUID?
        var transferDates: [Date]?
        var transferFailures: [Date]?
        var transferSuperseded: [Date]?
        struct Recommendation: Codable, Sendable {
            let from: Date
            let departure: Date?
        }
        var recommendations: [Recommendation]?
        var travelMode: String?
        var motionState: String?
        var serviceWindows: [DateInterval]?
        var expiredRecommendations: [DateInterval]?
        var tracksTriggers: Bool?
        var stage: String?
        var operations: [String: String]?
        var operationSummary: String? {
            operations?.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " · ")
        }
        var reloadReason: String?
        var accuracy: Double?
        var speedText: String { speed.map { String(format: "%.2f m/s", $0) } ?? "Unknown" }
        var statuses: Int?
        // Missing on pre-tracking builds. An empty array means coverage was evaluated.
        var projectedGaps: [DateInterval]?
        var next: Date?
        var timeline: Bool { kind == "Home Screen" }
        func incompleteStatus(in runs: [Run], at now: Date) -> String {
            // An unfinished record has no explicit cancellation signal.
            if runs.contains(where: { $0.kind == kind && $0.build == build && $0.finished != nil
                && (0...30).contains($0.start.timeIntervalSince(start)) && $0.start > start }) {
                return "Likely superseded"
            }
            return now.timeIntervalSince(start) < 60 ? "Possibly still running" : "Likely interrupted"
        }
        var cached: Bool {
            guard let estimateTime, let statuses else { return false }
            return statuses > 0 && estimateTime < start && source == "Maps estimate"
        }
    }

    struct Timing {
        struct Observation {
            let previous: Date
            let target: Date
            let start: Date
            let action: Bool
            let gap: TimeInterval
            var offset: TimeInterval { start.timeIntervalSince(target) }
        }

        var observations: [UUID: Observation] = [:]
        var requested = 0
        var observed = 0
        var delays: [TimeInterval] = []
        var pending: Date?
        var triggers: [UUID: Trigger] = [:]
        var evidence: [UUID: Run] = [:]
        var overlaps: [UUID: [Run]] = [:]
        var intervalsByMode: [String: [(requested: TimeInterval, actual: TimeInterval)]] = [:]
        var intervalsByPeriod: [String: [(requested: TimeInterval, actual: TimeInterval)]] = [:]
        var counts: [Trigger: Int] = [:]
        var automaticDelays: [TimeInterval] = []
        var automaticIntervals: [TimeInterval] = []
        var lastAutomatic: Date?
        var lastAutomaticCompletion: Date?
        var activities: [Run] = []

        init(runs: [Run], now: Date) {
            // Pair preparations by time, not cause: WidgetKit doesn't identify triggers.
            let cutoff = now.addingTimeInterval(-86400)
            var previous: Run?
            var action = false
            var manual: Run?
            var reload: Run?
            var widget: Run?
            var foreground: Run?
            for run in runs.filter({ $0.start <= now }).sorted(by: { $0.start < $1.start }) {
                if let activity = run.activity {
                    activities.append(run)
                    switch activity {
                    case .foreground: foreground = run
                    case .reload: reload = run
                    case .widget: widget = run
                    case .scheduleStart, .scheduleProgress, .scheduleResult: break
                    case .reversal: manual = run; action = true
                    }
                    continue
                }
                guard run.timeline else {
                    manual = run
                    action = true
                    continue
                }
                // Correlate bursts, but never attribute hours-late runs to a stale request.
                func recent(_ event: Run?, seconds: TimeInterval) -> Run? {
                    guard let event, event.build == run.build,
                          run.start.timeIntervalSince(event.start) <= seconds else { return nil }
                    return event
                }
                let trigger: Trigger
                let tap = recent(manual, seconds: 30)
                let app = recent(reload, seconds: 30) ?? recent(foreground, seconds: 10)
                let events = [tap, app, recent(widget, seconds: 30)].compactMap { $0 }.sorted { $0.start > $1.start }
                if let event = events.first {
                    evidence[run.id] = event
                    if events.count > 1 {
                        trigger = .overlap
                        overlaps[run.id] = events
                    } else {
                        trigger = tap != nil ? .manual : (event.activity == .widget ? .widget : .app)
                    }
                } else {
                    trigger = run.tracksTriggers == true ? .automatic : .unknown
                }
                triggers[run.id] = trigger
                if run.start >= cutoff { counts[trigger, default: 0] += 1 }
                if trigger == .automatic {
                    if let lastAutomatic, lastAutomatic >= cutoff {
                        automaticIntervals.append(run.start.timeIntervalSince(lastAutomatic))
                    }
                    lastAutomatic = run.start
                    if let end = run.finished, end <= now { lastAutomaticCompletion = max(lastAutomaticCompletion ?? end, end) }
                }
                if let prior = previous, let target = prior.next, let end = prior.finished,
                   end <= run.start {
                    let gap = (prior.projectedGaps ?? []).reduce(0.0) { sum, interval in
                        sum + max(0, min(interval.end, run.start).timeIntervalSince(max(interval.start, end)))
                    }
                    let match = Observation(previous: prior.start, target: target, start: run.start,
                                            action: action, gap: gap)
                    observations[run.id] = match
                    if end >= cutoff {
                        observed += 1
                        if !action && trigger != .overlap && match.offset >= 0 { delays.append(match.offset) }
                        if trigger == .automatic, prior.build == run.build, let mode = prior.travelMode {
                            intervalsByMode[mode, default: []].append((target.timeIntervalSince(prior.start),
                                                                       run.start.timeIntervalSince(prior.start)))
                        }
                        if trigger == .automatic, prior.build == run.build, let state = prior.motionState {
                            let hour = PATCOClock.calendar.component(.hour, from: prior.start)
                            let period = hour < 5 ? "00–05" : hour < 10 ? "05–10" : hour < 15 ? "10–15" : hour < 20 ? "15–20" : "20–24"
                            let group = "\(period) ET · \(state) · \(prior.travelMode ?? "Unknown mode")"
                            intervalsByPeriod[group, default: []].append((target.timeIntervalSince(prior.start),
                                                                         run.start.timeIntervalSince(prior.start)))
                        }
                        if trigger == .automatic, prior.build == run.build, match.offset >= 0 {
                            automaticDelays.append(match.offset)
                        }
                    }
                }
                previous = run
                action = false
                if let end = run.finished, end <= now, end >= cutoff, run.next != nil {
                    requested += 1
                }
            }
            if let end = previous?.finished, end <= now { pending = previous?.next }
        }
    }

    static func guidanceGaps(_ runs: [Run], at now: Date,
                             windows: KeyPath<Run, [DateInterval]?> = \.projectedGaps) -> [DateInterval] {
        let cutoff = now.addingTimeInterval(-86400)
        let timelines = runs.filter { $0.timeline && ($0.finished ?? .distantFuture) <= now }
            .sorted { ($0.finished ?? .distantPast) < ($1.finished ?? .distantPast) }
        var gaps: [DateInterval] = []
        for (index, run) in timelines.enumerated() {
            guard let completed = run.finished, let intervals = run[keyPath: windows] else { continue }
            // A replacement timeline cancels all remaining predictions on the old one.
            let limit = index + 1 < timelines.count ? timelines[index + 1].finished ?? now : now
            for interval in intervals {
                let start = max(cutoff, completed, interval.start)
                let end = min(limit, interval.end)
                guard end > start else { continue }
                if let previous = gaps.last, previous.end == start {
                    gaps[gaps.count - 1] = DateInterval(start: previous.start, end: end)
                } else {
                    gaps.append(DateInterval(start: start, end: end))
                }
            }
        }
        return gaps
    }

    struct Coverage {
        let usable: Double?
        let expired: TimeInterval
        var verified = 0, failed = 0, interrupted = 0, pending = 0, superseded = 0

        init(_ records: [Run], now: Date) {
            func duration(_ key: KeyPath<Run, [DateInterval]?>) -> Double {
                WidgetRefreshHealth.guidanceGaps(records, at: now, windows: key).reduce(0) { $0 + $1.duration }
            }
            let total = duration(\.serviceWindows)
            expired = duration(\.expiredRecommendations)
            let measured = records.map { row -> Run in
                var copy = row
                if copy.serviceWindows == nil { copy.projectedGaps = nil }
                return copy
            }
            let missing = WidgetRefreshHealth.guidanceGaps(measured, at: now).reduce(0) { $0 + $1.duration }
            usable = total > 0 ? max(0, 1 - missing / total) : nil
            let results = Dictionary(grouping: records.filter { $0.activity == .scheduleResult }, by: \.transfer)
            for start in records where start.activity == .scheduleStart && (0...86400).contains(now.timeIntervalSince(start.start)) {
                guard let id = start.transfer else { continue }
                let completed = Set((results[id] ?? []).flatMap { $0.transferDates ?? [] })
                let errors = Set((results[id] ?? []).flatMap { $0.transferFailures ?? [] })
                let replaced = Set((results[id] ?? []).flatMap { $0.transferSuperseded ?? [] })
                for date in start.transferDates ?? [] {
                    if errors.contains(date) { failed += 1 }
                    else if replaced.contains(date) { superseded += 1 }
                    else if completed.contains(date) { verified += 1 }
                    else if now.timeIntervalSince(start.start) >= SpecialScheduleSnapshot.checkWarningDelay { interrupted += 1 }
                    else { pending += 1 }
                }
            }
        }
    }

    @TaskLocal static var current: WidgetRefreshHealth?
    private let lock = NSLock()
    private var run: Run
    let collecting = DiagnosticCollection.health.enabled

    init(_ kind: String) {
        run = Run(id: UUID(), start: Date(), kind: kind)
        guard collecting else { return }
        run.build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        run.stage = "Started"
        run.tracksTriggers = true
        Self.store(run)
    }

    func update(_ change: (inout Run) -> Void) {
        guard collecting else { return }
        lock.lock()
        defer { lock.unlock() }
        guard run.finished == nil else { return }
        change(&run)
    }

    private var mapsRecoveryNeeded = false

    var needsMapsRecovery: Bool {
        lock.lock()
        defer { lock.unlock() }
        return mapsRecoveryNeeded
    }

    func recordMapsFailure(mode: String, count: Int, skipped: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        guard run.finished == nil else { return }
        mapsRecoveryNeeded = true
        guard collecting else { return }
        var operations = run.operations ?? [:]
        operations["\(mode) consecutive Maps failures"] = String(count)
        if skipped { operations["Maps skipped"] = "Duplicate automatic \(mode) request" }
        run.operations = operations
    }

    func recordOperation(_ name: String, since start: Date, outcome: String = "") {
        guard collecting else { return }
        let elapsed = String(format: "%.2fs", Date().timeIntervalSince(start))
        update {
            $0.operations = ($0.operations ?? [:]).merging([name: elapsed + outcome]) { _, new in new }
        }
    }

    func checkpoint(_ stage: String) {
        guard collecting else { return }
        lock.lock()
        guard run.finished == nil else { lock.unlock(); return }
        run.stage = stage
        let snapshot = run
        lock.unlock()
        Self.store(snapshot)
    }

    func finish() {
        guard collecting else { return }
        lock.lock()
        run.stage = "Completed"
        run.finished = Date()
        let completed = run
        lock.unlock()
        Self.store(completed)
    }

    // Eight rotating UTC day files cover the rolling seven days, including
    // partial days. Writes touch only today's bucket, not the full history.
    private static func access<T>(_ body: (URL) throws -> T) -> T? {
        #if SWIFT_PACKAGE
        // Desktop regression runs must not coordinate writes to the user's app group.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("widget-health-tests-\(ProcessInfo.processInfo.processIdentifier)")
        #else
        guard let root = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.rhome.patconext") else { return nil }
        #endif
        return try? SharedRoutePersistence.withCoordinatedAccess(root: root, lockName: "refresh-health.lock") {
            try body(root)
        }
    }

    private static func file(_ root: URL, _ slot: Int) -> URL {
        root.appendingPathComponent("widget-health-\(slot).json")
    }

    private static func read(_ url: URL) -> [Run] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Run].self, from: data)) ?? []
    }

    private static func store(_ run: Run) {
        guard DiagnosticCollection.health.enabled else { return }
        _ = access { root in
            let url = file(root, Int(run.start.timeIntervalSince1970 / 86400) % 8)
            var rows = read(url).filter { $0.start >= run.start.addingTimeInterval(-604800) && $0.id != run.id }
            rows.append(run)
            try JSONEncoder().encode(rows).write(to: url, options: .atomic)
        }
    }

    static func history(at now: Date) -> [Run] {
        access { root in
            (0..<8).flatMap { read(file(root, $0)) }
                .filter { (0...604800).contains(now.timeIntervalSince($0.start)) }
                .sorted { $0.start > $1.start }
        } ?? []
    }

    static func clear() {
        _ = access { root in
            for slot in 0..<8 { try? FileManager.default.removeItem(at: file(root, slot)) }
        }
    }
}

enum SharedWidgetDiagnostics {
    struct ReloadRequest: Codable {
        let id: UUID
        let date: Date
        let action: String
        let revision: Int
        let originId: String
        let destinationId: String

        func outcome(revision loadedRevision: Int?, originId loadedOrigin: String?, destinationId loadedDestination: String?) -> String {
            guard let loadedRevision else { return "No matching committed route revision" }
            if loadedRevision > revision { return "Requested revision superseded by a newer route" }
            if loadedRevision == revision && loadedOrigin == originId && loadedDestination == destinationId {
                return "Requested route loaded"
            }
            return "Route mismatch with reload request"
        }
    }

    private static let reloadRequestKey = "widgetDiagnosticReloadRequest"

    static var latestReloadRequest: ReloadRequest? {
        guard DiagnosticCollection.widget.enabled else { return nil }
        guard let data = defaults.data(forKey: reloadRequestKey) else { return nil }
        return try? JSONDecoder().decode(ReloadRequest.self, from: data)
    }

    static func recordReloadRequest(action: String, deliveryDescription: String = "both widget kinds") {
        guard DiagnosticCollection.widget.enabled else { return }
        guard !InstalledWidgets.current.isEmpty else { return }
        if Thread.isMainThread {
            SharedStorageExecutor.enqueue {
                recordReloadRequest(action: action, deliveryDescription: deliveryDescription)
            }
            return
        }
        guard let route = SharedRouteCoordinator.current() else {
            record("Widget reload requested", detail: "\(action); no committed route; \(deliveryDescription)")
            return
        }
        let request = ReloadRequest(id: UUID(), date: Date(), action: action, revision: route.revision,
                                    originId: route.originId, destinationId: route.destinationId)
        if let data = try? JSONEncoder().encode(request) {
            defaults.set(data, forKey: reloadRequestKey)
        }
        record("Widget reload requested", detail: "Request \(request.id); \(action); expected revision \(route.revision): \(route.originId) to \(route.destinationId); \(deliveryDescription); iOS delivery not confirmed",
               context: .init(component: "widget.reload", journeyID: route.journey?.key,
                    routeRevision: route.revision, decision: .pending))
    }

    struct Event: Codable, Identifiable {
        let id: UUID
        let date: Date
        var title: String
        var detail: String
        // Optional for compatibility with diagnostic logs saved before 1.4.
        var context: DiagnosticContext? = nil

        var exportLine: String {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .custom { date, encoder in
                var container = encoder.singleValueContainer()
                try container.encode(date.formatted(.iso8601.year().month().day()
                    .time(includingFractionalSeconds: true).timeZone(separator: .colon)))
            }
            encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(self), let line = String(data: data, encoding: .utf8) else {
                return "\(date.formatted(.iso8601)) | \(title) | \(detail)"
            }
            return line
        }
    }

    private static let suiteName = "group.com.rhome.patconext"
    private static let eventsKey = "widgetDiagnosticEvents"
    private static let limit = 100

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    static var events: [Event] {
        guard let data = defaults.data(forKey: eventsKey) else { return [] }
        return (try? JSONDecoder().decode([Event].self, from: data)) ?? []
    }

    static func record(_ title: String, detail: @autoclosure () -> String,
                       context: @autoclosure () -> DiagnosticContext? = nil) {
        guard DiagnosticCollection.widget.enabled, !InstalledWidgets.current.isEmpty else { return }
        var recent = events
        recent.insert(Event(id: UUID(), date: Date(), title: title, detail: detail(),
            context: context() ?? .init(component: "widget.diagnostics", decision: .informational)), at: 0)
        save(recent)
    }

    @discardableResult
    static func beginWidgetRun(manual: Bool = false, preparation: String? = nil) -> UUID {
        let id = UUID()
        guard DiagnosticCollection.widget.enabled else { return id }
        var recent = events
        recent.insert(
            Event(
                id: id,
                date: Date(),
                title: manual ? "Manual location check started" : "Widget timeline started",
                detail: "In progress",
                context: .init(component: "widget.timeline", decision: .pending)
            ),
            at: 0
        )
        if let preparation {
            recent.insert(Event(id: UUID(), date: Date(), title: "Home Screen preparation started",
                detail: preparation, context: .init(component: "widget.diagnostics", decision: .informational)), at: 0)
        }
        save(recent)
        return id
    }

    static func recordLocation(_ outcome: String, duration: TimeInterval, for id: UUID) {
        update(id) { event in
            let durationText = duration < 1 ? "<1 sec" : "\(Int(duration.rounded())) sec"
            event.detail = "\(outcome) in \(durationText)"
        }
    }

    static func finishWidgetRun(
        _ id: UUID,
        manual: Bool = false,
        departureCount: Int? = nil,
        nextReloadAt: Date? = nil,
        nextReloadReason: String? = nil
    ) {
        update(id) { event in
            let elapsed = Int(Date().timeIntervalSince(event.date).rounded())
            event.title = manual ? "Manual location check finished" : "Widget timeline prepared"
            event.context = .init(component: "widget.timeline", decision: .accepted)
            var details = event.detail == "In progress" ? [] : [event.detail]
            if let departureCount {
                details.append("\(departureCount) upcoming departures")
            }
            details.append("Completed in \(elapsed) sec")
            if let nextReloadAt {
                details.append("Next requested \(nextReloadAt.formatted(date: .omitted, time: .shortened))")
            }
            if let nextReloadReason {
                details.append(nextReloadReason)
            }
            event.detail = details.joined(separator: " · ")
        }
    }

    private static func update(_ id: UUID, change: (inout Event) -> Void) {
        guard DiagnosticCollection.widget.enabled else { return }
        var recent = events
        guard let index = recent.firstIndex(where: { $0.id == id }) else { return }
        change(&recent[index])
        save(recent)
    }

    private static func save(_ recent: [Event]) {
        guard DiagnosticCollection.widget.enabled else { return }
        var appCount = 0
        var widgetCount = 0
        let retained = recent.filter { event in
            if event.title.hasPrefix("App ") {
                appCount += 1
                return appCount <= limit
            }
            widgetCount += 1
            return widgetCount <= limit
        }
        if let data = try? JSONEncoder().encode(retained) {
            defaults.set(data, forKey: eventsKey)
        }
    }

    static func clear() {
        defaults.removeObject(forKey: eventsKey)
        defaults.removeObject(forKey: reloadRequestKey)
    }
}
