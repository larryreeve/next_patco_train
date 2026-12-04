import Combine
import CoreLocation
import Foundation
import Darwin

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

    static func record(_ title: String, detail: String, context: DiagnosticContext? = nil) {
        lock.lock()
        defer { lock.unlock() }
        let recent = load()
        let event = SharedWidgetDiagnostics.Event(id: UUID(), date: Date(), title: title, detail: detail,
            context: context ?? .init(component: "app.diagnostics", decision: .informational))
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
        return ([event] + events).filter {
            if isTripEvidence($0) { tripReadings += 1; return tripReadings <= 1000 }
            if isSample($0) { samples += 1; return samples <= 100 }
            transitions += 1
            return transitions <= 400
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
        guard let data = defaults.data(forKey: reloadRequestKey) else { return nil }
        return try? JSONDecoder().decode(ReloadRequest.self, from: data)
    }

    static func recordReloadRequest(action: String, deliveryDescription: String = "both widget kinds") {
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
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                try container.encode(formatter.string(from: date))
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

    static func record(_ title: String, detail: String, context: DiagnosticContext? = nil) {
        var recent = events
        recent.insert(Event(id: UUID(), date: Date(), title: title, detail: detail,
            context: context ?? .init(component: "widget.diagnostics", decision: .informational)), at: 0)
        save(recent)
    }

    @discardableResult
    static func beginWidgetRun(manual: Bool = false) -> UUID {
        let id = UUID()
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
        var recent = events
        guard let index = recent.firstIndex(where: { $0.id == id }) else { return }
        change(&recent[index])
        save(recent)
    }

    private static func save(_ recent: [Event]) {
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
