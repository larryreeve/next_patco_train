import Combine
import CoreLocation
import Foundation
import Darwin

enum StationAccessAllowance {
    // Provisional defaults, not measured station-specific access times.
    static let boardingMinutes = 1
    static func minutes(driving: Bool) -> Int {
        let platformAccessMinutes = driving ? 2 : 1
        return platformAccessMinutes + boardingMinutes
    }
    static let comfortableMarginMinutes = 5
}

enum RetiredDepartureSelection {
    static let key = "selectedDeparture.v1"
    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}

enum SharedRouteStationTime {
    static let key = "savedRouteStationMinutes.v1"
    static var defaults: UserDefaults { UserDefaults(suiteName: "group.com.rhome.patconext") ?? .standard }
    static func minutes(origin: String, destination: String, driving: Bool, defaults: UserDefaults? = nil) -> Int {
        let values = (defaults ?? self.defaults).dictionary(forKey: key) as? [String: [String: [String: Int]]] ?? [:]
        return min(30, max(0, values[origin]?[destination]?[driving ? "driving" : "walking"] ?? StationAccessAllowance.minutes(driving: driving)))
    }
    static func minutes(for departure: Departure, driving: Bool) -> Int {
        minutes(origin: departure.origin.id, destination: departure.destination.id, driving: driving)
    }
}

enum SharedTripState {
    static func firstRecommended<S: Sequence>(in candidates: S, at date: Date, expiry: Date?,
                                               comfortable: (S.Element) -> Bool) -> S.Element? {
        guard let expiry, date < expiry else { return nil }
        return candidates.first(where: comfortable)
    }

    struct Guidance: Codable, Equatable {
        let location: SharedCurrentLocationCache.Snapshot
        let mode: SharedReachabilityModeStore.Mode?
        let travelMinutes: Int
        let estimateSource: String
        var estimateFetchedAt: Date? = nil
        var estimateExpiresAt: Date? = nil
        private(set) var stationaryHistory: [SharedCurrentLocationCache.Snapshot]? = nil
        var stationaryConfirmed: Bool? = nil
        private(set) var positionConfirmed: Bool? = nil
        private(set) var displaced: Bool? = nil
        var distantDrivingFix: Bool? = nil
        var approachingOrigin: Bool? = nil
        var assessmentDetail: String? = nil

        static func resolve(origin: Station, departureDate: Date, location: CLLocation, now: Date,
                            walking: SharedTravelTimeEstimateCache.Estimate? = nil,
                            driving: SharedTravelTimeEstimateCache.Estimate? = nil) -> Self? {
            guard LocationGuidancePolicy.isUsable(location, maxAge: 180, now: now) else { return nil }
            let distance = location.distance(from: origin.location)
            guard distance <= 150 * 1_609.34 else { return nil }
            func latest(_ mode: SharedTravelTimeEstimateCache.Mode,
                        _ local: SharedTravelTimeEstimateCache.Estimate?) -> SharedTravelTimeEstimateCache.Estimate? {
                let cached = SharedTravelTimeEstimateCache.estimate(mode: mode, origin: origin, currentLocation: location, now: now)
                guard let local, local.isValid(for: origin, currentLocation: location, mode: mode, now: now),
                      local.fetchedAt > (cached?.fetchedAt ?? .distantPast) else { return cached }
                return local
            }
            let atStation = LocationGuidancePolicy.isAtStation(location, station: origin.location, now: now)
            let walk = atStation ? nil : latest(.walking, walking)
            let mode = atStation ? nil : SharedReachabilityModeStore.resolve(
                originId: origin.id, distanceToStation: distance,
                minutesUntilDeparture: Int(departureDate.timeIntervalSince(now) / 60),
                defaultsToWalking: origin.defaultsToWalkingForReachability, walkingEstimate: walk, now: now)
            let estimate = mode == .driving ? latest(.driving, driving) : walk
            let minutes = atStation ? 0 : estimate?.minutes ?? (mode == .driving ? 0 : max(1, Int(ceil(distance / 75))))
            let source = atStation ? "At station" : estimate != nil ? "Maps estimate"
                : mode == .driving ? "Driving estimate unavailable" : "Distance-based fallback"
            var result = Self(location: .init(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                horizontalAccuracy: location.horizontalAccuracy, timestamp: location.timestamp,
                speed: location.speed.isFinite && location.speed >= 0 ? location.speed : nil),
                mode: mode, travelMinutes: minutes, estimateSource: source,
                estimateFetchedAt: estimate?.fetchedAt,
                estimateExpiresAt: estimate?.expirationDate(mode: mode == .driving ? .driving : .walking, currentLocation: location))
            result.distantDrivingFix = mode == .driving && distance - location.horizontalAccuracy >= 2_000
            return result
        }

        // Allow for independent GPS errors, but never treat a large jump as indoor drift.
        private func driftLimit(_ accuracy: Double) -> Double {
            min(50, max(25, hypot(location.horizontalAccuracy, accuracy)))
        }

        mutating func corroborateStationaryPosition(with prior: Guidance?) {
            stationaryConfirmed = false
            positionConfirmed = false
            displaced = false
            stationaryHistory = nil
            assessmentDetail = nil
            guard let prior else {
                assessmentDetail = "No prior location for this route"
                return
            }
            guard mode != nil, mode == prior.mode else {
                assessmentDetail = prior.mode == nil ? "Prior fix had no travel mode" : "Travel mode changed"
                return
            }
            if location.horizontalAccuracy > 50 {
                let elapsed = location.timestamp.timeIntervalSince(prior.location.timestamp)
                if (0...180).contains(elapsed) {
                    displaced = (prior.location.speed ?? 0) > 0.5 ||
                        (elapsed == 0 && prior.displaced == true) ||
                        location.location.distance(from: prior.location.location) > location.horizontalAccuracy + prior.location.horizontalAccuracy
                }
                return
            }
            guard (0...50).contains(location.horizontalAccuracy),
                  location.speed.map({ (0...0.5).contains($0) }) != false else { return }

            // Keep distinct observations across rapid rebuilds, never across detected movement.
            let candidates = [prior.location] + (prior.stationaryHistory ?? [])
            var history: [SharedCurrentLocationCache.Snapshot] = []
            for old in candidates {
                let elapsed = location.timestamp.timeIntervalSince(old.timestamp)
                guard elapsed >= 0, elapsed <= 1800 else {
                    assessmentDetail = "No recent matching fix"
                    break
                }
                guard old.speed.map({ (0...0.5).contains($0) }) != false else {
                    assessmentDetail = "Earlier fix indicated movement"
                    break
                }
                guard (0...50).contains(old.horizontalAccuracy) else {
                    assessmentDetail = "Earlier fix too imprecise"
                    break
                }
                let separation = location.location.distance(from: old.location)
                guard separation <= driftLimit(old.horizontalAccuracy) else {
                    assessmentDetail = "Position changed beyond GPS uncertainty"
                    if history.isEmpty {
                        displaced = true
                    }
                    break
                }
                if elapsed == 0 {
                    displaced = prior.displaced
                    continue
                }
                history.append(old)
                if elapsed < 5 { assessmentDetail = "Fixes less than 5 s apart" }
                else if location.horizontalAccuracy > 25 || old.horizontalAccuracy > 25 || separation > 25 {
                    if elapsed >= 30 && separation <= 35 {
                        positionConfirmed = true
                    } else {
                        assessmentDetail = "Indoor confirmation needs 30 s and positions within 35 m"
                    }
                } else if old.speed == nil && location.speed == nil {
                    if elapsed >= 30 {
                        positionConfirmed = true
                    } else {
                        assessmentDetail = "Position-only confirmation needs 30 s"
                    }
                } else {
                    stationaryConfirmed = true
                    assessmentDetail = nil
                    break
                }
            }
            // Preserve the oldest supporting fix even during a burst of callbacks.
            if history.count > 5 {
                let anchor = history.last { $0.speed != nil && $0.horizontalAccuracy <= 25 }
                let oldest = history.suffix(1)
                history = Array(history.prefix(3)) + history.dropFirst(3).dropLast().filter {
                    $0.timestamp == anchor?.timestamp
                } + oldest
            }
            stationaryHistory = history
        }

        var stationaryReason: String {
            guard mode != nil, travelMinutes > 0 else { return "No travel estimate" }
            if movementDetected { return "Movement detected (3 min limit)" }
            if location.horizontalAccuracy > 50 {
                return homeDisplayExpiry > expirationDate ? "Distant drive, approximate position (5 min limit)" : "Insufficient location accuracy"
            }
            let reason = assessmentDetail ?? "No distinct supporting fix"
            guard homeDisplayExpiry > expirationDate else { return "Estimate not eligible for retention" }
            if stationaryConfirmed == true { return "Consistent fixes (30 min limit)" }
            if positionConfirmed == true { return "Probable stationary indoors (20 min limit)" }
            if location.speed == nil {
                return "Speed unknown (\(displayMinutes) min limit); " + reason
            }
            return "Single stationary fix (20 min limit); " + reason
        }

        var expirationDate: Date {
            if estimateSource == "At station" { return location.timestamp.addingTimeInterval(31) }
            let locationExpiry = location.timestamp.addingTimeInterval(180)
            guard estimateSource == "Maps estimate", let estimateFetchedAt else { return locationExpiry }
            return min(locationExpiry, estimateFetchedAt.addingTimeInterval(300), estimateExpiresAt ?? .distantFuture)
        }

        static func meaningfullyChanged(from previous: Guidance?, to current: Guidance?, at now: Date) -> Bool {
            switch (previous, current) {
            case (nil, nil): return false
            case let (old?, new?):
                return old.mode != new.mode || old.travelMinutes != new.travelMinutes
                    || old.estimateSource != new.estimateSource
                    || (old.expirationDate <= now) != (new.expirationDate <= now)
                    || (new.estimateSource == "Maps estimate" && new.expirationDate < old.expirationDate)
            default: return true
            }
        }

        var leaveByTimestamp: Date {
            min(location.timestamp, estimateFetchedAt ?? location.timestamp)
        }

        // A new timeline or a single refreshed input must not renew the other input.
        var homeWidgetExpiry: Date {
            min(expirationDate, leaveByTimestamp.addingTimeInterval(180))
        }

        func allowsHomeGuidance(at date: Date) -> Bool {
            date >= location.timestamp && date >= (estimateFetchedAt ?? location.timestamp)
                && date < homeWidgetExpiry
        }

        var movementDetected: Bool {
            displaced == true || (location.speed ?? 0) > 0.5
        }

        var recommendationExpiry: Date {
            if movementDetected {
                guard let estimateFetchedAt, estimateFetchedAt >= location.timestamp else { return .distantPast }
                return leaveByTimestamp.addingTimeInterval(180)
            }
            let limit: TimeInterval
            if limitedAccuracy { limit = 180 }
            else if stationaryConfirmed == true { limit = 1200 }
            else if location.speed == nil && positionConfirmed != true { limit = 300 }
            else { limit = 900 }
            return min(homeDisplayExpiry, leaveByTimestamp.addingTimeInterval(limit))
        }

        private var limitedAccuracy: Bool {
            location.horizontalAccuracy > 50 || (location.speed == nil && location.horizontalAccuracy > 25)
        }

        private var displayMinutes: Int {
            if location.horizontalAccuracy > 50 { return 5 }
            if stationaryConfirmed == true { return 30 }
            if positionConfirmed == true || location.speed != nil { return 20 }
            return location.horizontalAccuracy <= 25 ? 15 : 10
        }

        // Display only: never extend the cache lifetime for a live Maps request.
        var homeDisplayExpiry: Date {
            if movementDetected, let estimateFetchedAt, estimateFetchedAt < location.timestamp {
                return location.timestamp
            }
            guard !movementDetected,
                  location.horizontalAccuracy > 0,
                  location.horizontalAccuracy <= 50 || (mode == .driving && distantDrivingFix == true && location.horizontalAccuracy <= 150),
                  mode != nil,
                  travelMinutes > 0 else { return expirationDate }
            let lifetime = TimeInterval(displayMinutes * 60)
            let limit = location.timestamp.addingTimeInterval(lifetime)
            if estimateSource == "Distance-based fallback", mode == .walking { return limit }
            guard estimateSource == "Maps estimate", let fetched = estimateFetchedAt,
                  let expiry = estimateExpiresAt,
                  expiry >= fetched.addingTimeInterval(300) else { return expirationDate }
            return min(limit, fetched.addingTimeInterval(lifetime))
        }

        func renewalDate(at now: Date) -> Date {
            let expiry = homeDisplayExpiry
            var target = expiry.addingTimeInterval(-min(180, expiry.timeIntervalSince(now) * 0.2))
            // Once a renewal is overdue, use the remaining display window for retry backoff.
            let renewal = leaveByTimestamp.addingTimeInterval(600)
            if expiry > expirationDate {
                target = min(target, renewal > now ? renewal : now.addingTimeInterval(300))
            }
            return max(now.addingTimeInterval(60), target)
        }

        func canDisplayRetainedEstimate(at date: Date) -> Bool {
            date >= expirationDate && date < homeDisplayExpiry &&
                LocationGuidancePolicy.isUsable(location.location, maxAge: 1800, now: date)
        }

        func canReuseOnHomeScreen(at now: Date, latest: CLLocation?) -> Bool {
            guard mode != nil, travelMinutes > 0, now < homeDisplayExpiry,
                  hasFreshMapsEstimate(at: now) || canDisplayRetainedEstimate(at: now)
                    || (mode == .walking && estimateSource == "Distance-based fallback"
                        && LocationGuidancePolicy.isUsable(location.location, maxAge: 180, now: now))
            else { return false }
            guard let latest, latest.timestamp > location.timestamp else { return true }
            // A newer reading must corroborate the original stationary position.
            return homeDisplayExpiry > expirationDate
                && LocationGuidancePolicy.isUsable(latest, maxAge: 1800, now: now)
                && (0...50).contains(latest.horizontalAccuracy)
                && latest.speed.isFinite && latest.speed <= 0.5
                && latest.distance(from: location.location) <= min(35, driftLimit(latest.horizontalAccuracy))
        }

        func hasFreshMapsEstimate(at date: Date) -> Bool {
            if movementDetected, let estimateFetchedAt, estimateFetchedAt < location.timestamp { return false }
            guard estimateSource == "Maps estimate", let estimateFetchedAt,
                  mode != nil, travelMinutes > 0,
                  LocationGuidancePolicy.isUsable(location.location, maxAge: 180, now: date) else { return false }
            return (0..<300).contains(date.timeIntervalSince(estimateFetchedAt)) && date < expirationDate
        }
    }

    struct CatchResult {
        enum Status { case atStation, comfortable, tight, probablyMissed, tooLate }
        let status: Status
        let mode: SharedReachabilityModeStore.Mode?
        let travelMinutes: Int
        let arrivalAtStation: Date
        let leaveBy: Date

        var isMakeable: Bool {
            switch status {
            case .atStation, .comfortable, .tight: true
            case .probablyMissed, .tooLate: false
            }
        }
    }

    // Each surface evaluates one immutable set of inputs per render, not per row.
    struct Decision {
        let origin: Station
        let destination: Station
        let guidance: Guidance?
        let schedule: SpecialScheduleSnapshot
        let allowRetainedEstimate: Bool

        func catchResult(for departure: Departure, at date: Date, enforceOneHourLimit: Bool = false) -> CatchResult? {
            guard !schedule.hasFailedPDF(for: departure.serviceDate) else { return nil }
            let retained = allowRetainedEstimate && guidance?.canDisplayRetainedEstimate(at: date) == true
            guard SharedCacheValidation.date(date), SharedCacheValidation.date(departure.departureDate),
                  departure.origin.id == origin.id, departure.destination.id == destination.id,
                  departure.departureDate >= date,
                  !enforceOneHourLimit || departure.departureDate.timeIntervalSince(date) <= 3600,
                  !departure.isRemovedBySpecialSchedule, let guidance,
                  (0...SharedCacheValidation.maximumTravelMinutes).contains(guidance.travelMinutes),
                  guidance.location.hasValidValues,
                  retained || LocationGuidancePolicy.isUsable(guidance.location.location, maxAge: 180, now: date) else { return nil }
            let location = guidance.location.location
            if LocationGuidancePolicy.isAtStation(location, station: origin.location, now: date) {
                return .init(status: .atStation, mode: nil, travelMinutes: 0,
                             arrivalAtStation: date, leaveBy: departure.departureDate)
            }
            guard date.timeIntervalSince(guidance.leaveByTimestamp) < 180 || guidance.homeDisplayExpiry > guidance.expirationDate,
                  let mode = guidance.mode,
                  retained || (mode != .driving && guidance.estimateSource != "Maps estimate")
                    || guidance.hasFreshMapsEstimate(at: date) else { return nil }
            let buffer = SharedRouteStationTime.minutes(for: departure, driving: mode == .driving)
            let spare = Int(floor(departure.departureDate.timeIntervalSince(date) / 60)) - guidance.travelMinutes - buffer
            let status: CatchResult.Status = spare >= StationAccessAllowance.comfortableMarginMinutes ? .comfortable : spare >= 0 ? .tight : spare < -5 ? .tooLate : .probablyMissed
            return .init(status: status, mode: mode, travelMinutes: guidance.travelMinutes,
                         arrivalAtStation: date.addingTimeInterval(Double(guidance.travelMinutes) * 60),
                         leaveBy: departure.departureDate.addingTimeInterval(-(Double(guidance.travelMinutes) + Double(buffer)) * 60))
        }
    }

    // A detached value snapshot; no mutable reference state crosses the storage queue.
    struct Snapshot: Codable, Equatable, @unchecked Sendable {
        let schema: Int
        let routeRevision: Int
        let origin: Station
        let destination: Station
        fileprivate(set) var preparedAt: Date
        let departures: [Departure]
        let scheduleVersion: String?
        let scheduleExpired: Bool
        let scheduleExpiresAt: Date?
        let specialSchedules: [PATCOSpecialSchedule]
        private(set) var guidance: Guidance?
        let lastBroadcastAt: Date
        var specialScheduleRevision: String? = nil
        var homeFallback: Guidance? = nil
        // Evidence only: never present this as current travel guidance.
        var stationaryEvidence: Guidance? = nil

        // Keep display-only estimates out of app, action completion and Lock Screen decisions.
        func forHomeDisplay(at now: Date) -> Snapshot {
            guard let homeFallback, homeFallback.canReuseOnHomeScreen(at: now, latest: guidance?.location.location)
            else { return self }
            var copy = self
            copy.guidance = homeFallback
            return copy
        }

        func isScheduleExpired(at date: Date) -> Bool {
            scheduleExpired || scheduleExpiresAt.map { date >= $0 } == true
        }

        func upcoming(at date: Date, limit: Int? = nil) -> [Departure] {
            let result = departures.filter { $0.departureDate >= date && !$0.isRemovedBySpecialSchedule }
            return limit.map { Array(result.prefix($0)) } ?? result
        }

        func decision(schedule: SpecialScheduleSnapshot, allowRetainedEstimate: Bool = false) -> Decision {
            .init(origin: origin, destination: destination, guidance: guidance, schedule: schedule,
                  allowRetainedEstimate: allowRetainedEstimate)
        }

        func catchResult(for departure: Departure, at date: Date, enforceOneHourLimit: Bool = true,
                         allowRetainedEstimate: Bool = false) -> CatchResult? {
            decision(schedule: (try? SpecialScheduleSnapshotStore.shared.read()) ?? .init(), allowRetainedEstimate: allowRetainedEstimate)
                .catchResult(for: departure, at: date, enforceOneHourLimit: enforceOneHourLimit)
        }
    }

    struct Update: Sendable {
        let snapshot: Snapshot
        let shouldReloadWidgets: Bool
    }

    static func prepare(routeRevision: Int, location: CLLocation?, locationAllowed: Bool = true,
                        now: Date = Date()) async -> Update? {
        await SharedStorageExecutor.run {
            update(store: PATCOScheduleStore(), routeRevision: routeRevision, location: location,
                   locationAllowed: locationAllowed, now: now, reuseLoadedStore: true, coalesceAppWrites: true)
        }
    }

    static func currentAsync() async -> Snapshot? {
        await SharedStorageExecutor.run { current() }
    }

    // Uses the route coordinator's file lock so a result cannot commit across a route change.
    private static func locked<T>(directory: URL?, body: (URL, SharedRouteCoordinator.Route) -> T?) -> T? {
        guard let root = directory ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.rhome.patconext") else { return nil }
        do {
            return try SharedRoutePersistence.withCoordinatedAccess(root: root) {
                let route = try JSONDecoder().decode(SharedRouteCoordinator.Route.self,
                                                     from: Data(contentsOf: root.appendingPathComponent("resolved-route.json")))
                return body(root, route)
            }
        } catch { return nil }
    }

    static func current(directory: URL? = nil, scheduleStore: SpecialScheduleSnapshotStore? = nil) -> Snapshot? {
        locked(directory: directory) { root, route in
            guard let snapshot = read(root), snapshot.schema == 1, snapshot.routeRevision == route.revision,
                  snapshot.origin.id == route.originId, snapshot.destination.id == route.destinationId else { return nil }
            if let cache = scheduleStore ?? (directory == nil ? .shared : nil) {
                guard let authoritative = try? cache.read(), snapshot.specialScheduleRevision == authoritative.revision else { return nil }
            }
            return snapshot
        }
    }

    private static func read(_ root: URL) -> Snapshot? {
        guard let snapshot = (try? Data(contentsOf: root.appendingPathComponent("trip-state.json"))).flatMap({
            try? JSONDecoder().decode(Snapshot.self, from: $0)
        }), snapshot.schema == 1,
            (0...1_000_000_000).contains(snapshot.routeRevision),
            SharedCacheValidation.date(snapshot.preparedAt),
            SharedCacheValidation.date(snapshot.lastBroadcastAt),
            snapshot.scheduleExpiresAt.map(SharedCacheValidation.date) != false,
            snapshot.departures.count <= 2000,
            snapshot.departures.allSatisfy({ departure in
                SharedCacheValidation.date(departure.serviceDate)
                    && SharedCacheValidation.date(departure.departureDate)
                    && SharedCacheValidation.date(departure.arrivalDate)
                    && departure.arrivalDate >= departure.departureDate
                    && departure.arrivalDate.timeIntervalSince(departure.departureDate) <= 24 * 3600
            }),
            [snapshot.guidance, snapshot.homeFallback, snapshot.stationaryEvidence].compactMap({ $0 }).allSatisfy({ guidance in
                (0...SharedCacheValidation.maximumTravelMinutes).contains(guidance.travelMinutes)
                    && guidance.location.hasValidValues
                    && guidance.estimateFetchedAt.map(SharedCacheValidation.date) != false
            }) else { return nil }
        return snapshot
    }

    static func update(store: PATCOScheduleStore, routeRevision: Int, location: CLLocation?,
                       locationAllowed: Bool = true, now: Date = Date(), directory: URL? = nil,
                       specialSchedules: [PATCOSpecialSchedule] = [],
                       scheduleStore: SpecialScheduleSnapshotStore? = nil,
                       reuseLoadedStore: Bool = false,
                       coalesceAppWrites: Bool = false,
                       beforeCommit: () -> Void = {}) -> Update? {
        // Compute schedules without holding the route lock needed by interactive actions.
        guard let preparedRoute = SharedRouteCoordinator.current(directory: directory),
              preparedRoute.revision == routeRevision else { return nil }
        let store = directory == nil && !reuseLoadedStore ? PATCOScheduleStore() : store
        guard let origin = store.station(for: preparedRoute.originId),
              let destination = store.station(for: preparedRoute.destinationId), store.loadError == nil else { return nil }
        let cache = scheduleStore ?? (directory == nil ? .shared : nil)
        let authoritative = cache.flatMap { try? $0.read() }
        guard cache == nil || authoritative != nil else { return nil }
        let specials = authoritative?.schedules(for: SpecialScheduleSnapshot.window(now)) ?? specialSchedules
        store.applySpecialSchedules(specials)
        let preparedDepartures = store.departures(from: origin, to: destination, after: now, limit: 500)
            .filter { !$0.isRemovedBySpecialSchedule }
        beforeCommit()
        return locked(directory: directory) { root, route -> Update? in
            guard route.revision == routeRevision else { return nil }
            if let cache {
                guard let latest = try? cache.read(), latest.revision == authoritative?.revision else { return nil }
            }
            let previous = read(root)
            if let previous, previous.routeRevision == routeRevision,
               previous.specialScheduleRevision == authoritative?.revision, previous.preparedAt > now {
                return .init(snapshot: previous, shouldReloadWidgets: false)
            }
            var departures = preparedDepartures
            if previous?.routeRevision == routeRevision {
                // Preserve identity across refreshes for the same scheduled departure.
                let priorIDs = Dictionary(previous!.departures.map {
                    ("\($0.trip.id)|\($0.departureDate.timeIntervalSince1970)", $0.id)
                }, uniquingKeysWith: { first, _ in first })
                for index in departures.indices {
                    if let id = priorIDs["\(departures[index].trip.id)|\(departures[index].departureDate.timeIntervalSince1970)"] {
                        departures[index].id = id
                    }
                }
            }
            var best = locationAllowed ? location : nil
            if locationAllowed, let older = previous?.guidance?.location.location,
               LocationGuidancePolicy.isUsable(older, maxAge: 180, now: now),
               best.map({ !LocationGuidancePolicy.isUsable($0, maxAge: 180, now: now) || $0.timestamp < older.timestamp }) ?? true {
                best = older
            }
            var guidance = best.flatMap {
                Guidance.resolve(origin: origin, departureDate: departures.first?.departureDate ?? now, location: $0, now: now)
            }
            if guidance?.estimateSource == "At station" {
                SharedReachabilityModeStore.clearOnArrival(originId: origin.id)
            }
            let routeChanged = previous?.routeRevision != routeRevision
            let priorFix = previous?.guidance ?? previous?.stationaryEvidence ?? previous?.homeFallback
            var evidence: Guidance?
            if !routeChanged {
                guidance?.corroborateStationaryPosition(with: priorFix)
                if locationAllowed, best == nil, let priorFix, priorFix.mode != nil,
                   !priorFix.movementDetected, (0...50).contains(priorFix.location.horizontalAccuracy),
                   (0...1800).contains(now.timeIntervalSince(priorFix.location.timestamp)) {
                    evidence = priorFix
                }
            }
            if let best, let mode = guidance?.mode {
                let prior = routeChanged ? nil : previous?.guidance
                if let prior, prior.mode == mode, prior.location.timestamp == best.timestamp {
                    guidance?.approachingOrigin = prior.approachingOrigin
                } else {
                    guidance?.approachingOrigin = WidgetTimelinePolicy.isApproaching(best,
                        since: prior?.location.location, origin: origin.location, driving: mode == .driving, now: now)
                }
            }
            var homeFallback: Guidance?
            if locationAllowed, !routeChanged, let previous,
               previous.origin.id == origin.id, previous.destination.id == destination.id,
               let prior = previous.homeFallback ?? previous.guidance,
               let mode = prior.mode,
               guidance == nil || (guidance?.mode == mode &&
                   (guidance?.estimateSource == "Driving estimate unavailable" ||
                    (guidance?.estimateSource == "Distance-based fallback" && prior.estimateSource == "Maps estimate"))),
               SharedReachabilityModeStore.savedMode(originId: origin.id, at: now) == mode,
               !SharedWidgetReachabilityState.blocksCatchability(originId: origin.id),
               prior.canReuseOnHomeScreen(at: now, latest: best) {
                homeFallback = prior
            }
            let scheduleChanged = previous?.scheduleVersion != store.scheduleFeedVersion
                || previous?.specialScheduleRevision != authoritative?.revision
                || previous?.specialSchedules != specials
                || previous?.departures.first?.departureDate != departures.first?.departureDate
            // Coalesce cross-surface reloads; timeline generation must not create a reload loop.
            let guidanceChanged = Guidance.meaningfullyChanged(from: previous?.guidance, to: guidance, at: now)
            let broadcast = routeChanged || scheduleChanged || guidanceChanged || now.timeIntervalSince(previous?.lastBroadcastAt ?? .distantPast) >= 180
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
            let expiration = store.scheduleFeedEndDate.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
            let snapshot = Snapshot(schema: 1, routeRevision: routeRevision, origin: origin, destination: destination,
                                    preparedAt: now, departures: departures, scheduleVersion: store.scheduleFeedVersion,
                                    scheduleExpired: store.feed?.isExpired(on: now) ?? true, scheduleExpiresAt: expiration,
                                    specialSchedules: specials,
                                    guidance: guidance, lastBroadcastAt: broadcast ? now : previous!.lastBroadcastAt,
                                    specialScheduleRevision: authoritative?.revision, homeFallback: homeFallback,
                                    stationaryEvidence: evidence)
            // A second pass after a cache hit need not rewrite the same trip.
            // Never extend freshness or suppress a broadcast or widget action.
            if coalesceAppWrites, !broadcast, let previous,
               (0..<2).contains(now.timeIntervalSince(previous.preparedAt)) {
                var comparable = snapshot
                comparable.preparedAt = previous.preparedAt
                if previous == comparable {
                    return .init(snapshot: previous, shouldReloadWidgets: false)
                }
            }
            do {
                try JSONEncoder().encode(snapshot).write(to: root.appendingPathComponent("trip-state.json"), options: .atomic)
                return .init(snapshot: snapshot, shouldReloadWidgets: broadcast)
            } catch { return nil }
        }
    }
}
