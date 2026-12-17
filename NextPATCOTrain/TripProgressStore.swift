import Combine
import CoreLocation
import Foundation

@MainActor
final class TripProgressStore: ObservableObject, JourneyProgressRecording {
    @Published private(set) var tripKey: String?
    @Published private(set) var session: JourneyProgressSession?
    @Published private(set) var progress = TripLocationProgress()
    private static var defaultPreferences: UserDefaults {
        #if DEBUG && targetEnvironment(simulator)
        if let testID = ProcessInfo.processInfo.environment["PATCO_TEST_ROUTE_DIRECTORY"] {
            return UserDefaults(suiteName: "patco.tests.\(testID)")!
        }
        #endif
        return .standard
    }
    private let defaults: UserDefaults
    let routes: JourneyRouteStore
    private let now: () -> Date
    private let geometry: PATCOTrackGeometry?
    private let recordDiagnostic: (String, String, DiagnosticContext) -> Void
    private let customDiagnostic: Bool
    private var lastPersistedAt: Date?
    private let actions = MainActorSerialActions()

    init(defaults: UserDefaults? = nil, routes: JourneyRouteStore? = nil,
         geometry: PATCOTrackGeometry? = .bundled,
         recordDiagnostic: ((String, String, DiagnosticContext) -> Void)? = nil,
         now: @escaping () -> Date = Date.init) {
        self.routes = routes ?? .live()
        self.now = now
        self.geometry = geometry
        self.customDiagnostic = recordDiagnostic != nil
        self.recordDiagnostic = recordDiagnostic ?? { title, detail, context in
            ArrivalDiagnostics.record(title, detail: detail, context: context)
        }
        self.defaults = defaults ?? Self.defaultPreferences
        let routes = self.routes
        let defaults = self.defaults
        tripKey = defaults.string(forKey: "tripProgressKey")
        if let data = defaults.data(forKey: "journeyProgressSession") {
            session = try? JSONDecoder().decode(JourneyProgressSession.self, from: data)
        }
        if let data = defaults.data(forKey: "tripProgress"),
           let saved = try? JSONDecoder().decode(TripLocationProgress.self, from: data) { progress = saved }
        let legacySession = session
        session = nil
        actions.submit { [weak self] in
            guard let self else { return }
            if let route = await routes.current(), route.journey == nil,
               let legacySession, legacySession.isActive(at: now()) {
                _ = await routes.begin(legacySession, route.revision, now(), false)
                _ = await routes.save(self.progress, legacySession.key, now())
            }
            await self.synchronizeNow()
        }
    }

    func synchronize() async {
        await actions.submit { await self.synchronizeNow() }.value
    }

    @discardableResult
    private func synchronizeNow() async -> SharedRouteCoordinator.Route? {
        guard let route = await routes.expire(now()) else { return nil }
        let changedTrip = session?.key != route.journey?.key
        session = route.journey
        if changedTrip {
            tripKey = session?.key
            progress = route.journeyProgress ?? TripLocationProgress()
            lastPersistedAt = nil
        }
        return route
    }

    func begin(_ proposed: JourneyProgressSession, explicitRestart: Bool = false) async {
        let requested = Date()
        await actions.submit {
            let started = Date()
            let route = await self.beginNow(proposed, explicitRestart: explicitRestart)
            let accepted = self.session?.key == proposed.key && self.session?.isActive(at: self.now()) == true
            var context = DiagnosticContext(component: "app.trip", journeyID: proposed.key,
                routeRevision: route?.revision, decision: accepted ? .accepted : .rejected,
                rejectionReason: accepted ? nil : "Tracking request did not become the active journey")
            context.trackingSession = proposed
            self.recordDiagnostic("Tracking startup",
                "Queue \(Int(started.timeIntervalSince(requested) * 1000)) ms; storage \(Int(Date().timeIntervalSince(started) * 1000)) ms; accepted \(accepted)", context)
        }.value
    }

    private func beginNow(_ proposed: JourneyProgressSession, explicitRestart: Bool = false) async -> SharedRouteCoordinator.Route? {
        guard let snapshot = await synchronizeNow() else { return nil }
        let key = proposed.key
        guard session?.key != key else { return snapshot }
        guard let route = await routes.begin(proposed, snapshot.revision, now(), explicitRestart),
              route.journey?.key == key else { return snapshot }
        session = route.journey
        progress = route.journeyProgress ?? TripLocationProgress()
        lastPersistedAt = nil
        tripKey = key
        defaults.set(tripKey, forKey: "tripProgressKey")
        defaults.set(try? JSONEncoder().encode(progress), forKey: "tripProgress")
        defaults.removeObject(forKey: "journeyProgressSession")
        return route
    }

    func complete(arrivingAt name: String) async {
        // Completion is committed with the route, never inferred from a display name here.
        await synchronize()
    }

    func record(_ location: CLLocation, stations: [Station]) async {
        await actions.submit { await self.recordNow(location, stations: stations) }.value
    }

    private func recordNow(_ location: CLLocation, stations: [Station]) async {
        let snapshot = await synchronizeNow()
        let evaluatedAt = now()
        guard let session, session.isActive(at: evaluatedAt),
              let origin = stations.first(where: { $0.name == session.originName }) else { return }
        let ordered = [origin] + session.stops.compactMap { stop in
            stations.first { $0.name == stop.name }
        }
        guard ordered.count == session.stops.count + 1 else { return }
        let key = session.key
        let newTrip = tripKey != key
        if newTrip { tripKey = key; progress = TripLocationProgress(); lastPersistedAt = nil }
        let before = customDiagnostic || DiagnosticCollection.arrivals.enabled ? progress.diagnosticState : nil
        var next = progress
        var scheduled = Dictionary(uniqueKeysWithValues: zip(ordered.dropFirst(), session.stops).map {
            ($0.0.id, $0.1.arrival)
        })
        scheduled[origin.id] = session.departure
        next.observe(location, stations: ordered, geometry: geometry,
                     departure: session.departure, arrival: session.arrival, now: evaluatedAt,
                     stationArrivals: scheduled)
        var persistence = TripDiagnosticEvidence.Persistence.unchanged
        func logEvidence() {
            guard let before else { return }
            let context = DiagnosticContext.tripReading(location, stations: ordered, geometry: geometry,
                session: session, revision: snapshot?.revision, now: evaluatedAt, scheduled: scheduled,
                before: before, after: next.diagnosticState, persistence: persistence)
            let detail = context.rejectionReason ?? next.undergroundStatus
                ?? "Precise location evaluated; station and passage results in trip evidence"
            recordDiagnostic("Trip location evidence", detail, context)
            if persistence != .failed, next.undergroundStatus != before.decisionDetail,
               let status = next.undergroundStatus {
                recordDiagnostic("Underground trip estimate", status,
                    .init(component: "app.trip", journeyID: key, routeRevision: snapshot?.revision,
                          observationTimestamp: location.timestamp, confidence: context.confidence,
                          decision: context.decision, rejectionReason: context.rejectionReason))
            }
        }
        defer { logEvidence() }
        guard newTrip || next != progress else { return }
        let changedStations = next.detectedStationIds != progress.detectedStationIds
            || next.inferredStationIds != progress.inferredStationIds
        let shouldSave = newTrip || changedStations
            || next.undergroundPassageEvidenceAt != progress.undergroundPassageEvidenceAt
            || next.arrivalAnchorAt != progress.arrivalAnchorAt
            || next.estimatedNearbyStation(stations: ordered, now: evaluatedAt)?.id
                != progress.estimatedNearbyStation(stations: ordered, now: evaluatedAt)?.id
            || next.observedDepartureTimes != progress.observedDepartureTimes
            || (next.positionAt?.timeIntervalSince(lastPersistedAt ?? .distantPast) ?? 0) >= 10
        if shouldSave {
            guard let committed = await routes.save(next, key, now()),
                  committed.journey?.key == key, committed.journey?.isActive(at: now()) == true,
                  committed.journeyProgress == next else {
                persistence = .failed
                await synchronizeNow()
                return
            }
            defaults.set(key, forKey: "tripProgressKey")
            defaults.set(try? JSONEncoder().encode(next), forKey: "tripProgress")
            lastPersistedAt = next.positionAt
            persistence = .committed
        } else {
            persistence = .memoryOnly
        }
        progress = next
    }
}

#if DEBUG && targetEnvironment(simulator)
extension TripProgressStore {
    func installArrivalPreview(departure: Departure, stops: [TripDetailStop], anchorIndex: Int, now: Date) {
        let key = "arrival-preview"
        tripKey = key
        session = JourneyProgressSession(key: key,
            deepLink: "patconext://departure?origin=\(departure.origin.id)&destination=\(departure.destination.id)&departure=\(departure.departureDate.timeIntervalSince1970)",
            originName: departure.origin.name, destinationName: departure.destination.name,
            departure: departure.departureDate, arrival: departure.arrivalDate,
            stops: stops.dropFirst().enumerated().map { index, stop in
                .init(name: stop.station.name, arrival: departure.departureDate.addingTimeInterval(Double(index + 1) * 120))
            })
        progress = TripLocationProgress()
        let stale = ProcessInfo.processInfo.arguments.contains("-staleTrackingPreview")
        let projected = ProcessInfo.processInfo.arguments.contains("-projectedTrackingPreview")
        let reading = CLLocation(coordinate: stops[anchorIndex].station.coordinate, altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: -1,
            timestamp: now.addingTimeInterval(stale ? -601 : projected ? -180 : -20))
        progress.observe(reading, stations: stops.map(\.station), geometry: PATCOTrackGeometry.bundled,
            departure: departure.departureDate, arrival: departure.arrivalDate, now: reading.timestamp)
        if ProcessInfo.processInfo.arguments.contains("-undergroundTrackingPreview") {
            progress = TripLocationProgress()
            let scheduled = Dictionary(uniqueKeysWithValues: stops.enumerated().map {
                ($0.element.station.id, departure.departureDate.addingTimeInterval(Double($0.offset) * 120))
            })
            for age in [20.0, 10, 4] {
                let coarse = CLLocation(coordinate: stops[anchorIndex].station.coordinate, altitude: 0,
                    horizontalAccuracy: 1414, verticalAccuracy: 1, course: -1, speed: -1,
                    timestamp: now.addingTimeInterval(-age))
                progress.observe(coarse, stations: stops.map(\.station), geometry: nil,
                    departure: departure.departureDate, arrival: departure.arrivalDate,
                    now: coarse.timestamp, stationArrivals: scheduled)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-departureTimesPreview"), anchorIndex + 1 < stops.count {
            let anchor = stops[anchorIndex].station
            let next = stops[anchorIndex + 1].station
            let fraction = 220 / anchor.location.distance(from: next.location)
            let point = CLLocationCoordinate2D(
                latitude: anchor.latitude + (next.latitude - anchor.latitude) * fraction,
                longitude: anchor.longitude + (next.longitude - anchor.longitude) * fraction)
            let geometry = PATCOTrackGeometry(shapes: [stops.map { [$0.station.latitude, $0.station.longitude] }])
            let exit = CLLocation(coordinate: point, altitude: 0, horizontalAccuracy: 5,
                verticalAccuracy: 1, course: -1, speed: 10, timestamp: now.addingTimeInterval(-5))
            progress.observe(exit, stations: stops.map(\.station), geometry: geometry,
                departure: departure.departureDate, arrival: departure.arrivalDate, now: exit.timestamp)
        }
        if ProcessInfo.processInfo.arguments.contains("-untrackedTrackingPreview") { session = nil; tripKey = nil }
        if ProcessInfo.processInfo.arguments.contains("-completedTrackingPreview"), var finished = session {
            JourneyCoordinator.transition(&finished, event: .arrive)
            session = finished
        }
    }
}
#endif
