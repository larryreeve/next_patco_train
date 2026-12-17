import Combine
import CoreLocation
import Foundation
import Darwin

enum SharedCacheValidation {
    static let maximumTravelMinutes = 24 * 60

    static func date(_ value: Date) -> Bool {
        let seconds = value.timeIntervalSince1970
        return seconds.isFinite && (-2_208_988_800...7_258_118_400).contains(seconds)
    }

    static func coordinate(latitude: Double, longitude: Double) -> Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    static func travelMinutes(seconds: TimeInterval) -> Int? {
        guard seconds.isFinite, seconds >= 0, seconds <= Double(maximumTravelMinutes) * 60 else { return nil }
        return max(1, Int(ceil(seconds / 60)))
    }
}

// App and extension run in separate processes. Coordinate only the claim, never
// hold a file lock while waiting on Core Location or Maps. No coordinates on disk.
struct SharedRefreshClaim: Sendable {
    enum Work: String, Sendable { case location, walking, driving }
    private struct Owner: Codable {
        let id: UUID
        let revision: Int?
        let started: Date
    }
    private let root: URL?
    private let work: Work
    private let id: UUID
    private var file: URL? { root?.appendingPathComponent("refresh-\(work.rawValue).json") }

    static func begin(_ work: Work, revision: Int? = nil, directory: URL? = nil,
                      now: Date = Date()) -> Self? {
        let directory = directory ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetReachabilitySettings.suiteName)
        let claim = Self(root: directory, work: work, id: UUID())
        guard let directory, let file = claim.file else { return claim }
        do {
            return try SharedRoutePersistence.withCoordinatedAccess(root: directory, lockName: "refresh-claim.lock") {
                if let owner = claim.owner, owner.revision == revision,
                   (0..<8).contains(now.timeIntervalSince(owner.started)) { return nil }
                let owner = Owner(id: claim.id, revision: revision, started: now)
                try JSONEncoder().encode(owner).write(to: file, options: .atomic)
                return claim
            }
        } catch {
            // Losing coordination must not disable refreshes.
            return Self(root: nil, work: work, id: claim.id)
        }
    }

    private var owner: Owner? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Owner.self, from: data)
    }

    func finish() {
        guard let root, let file else { return }
        try? SharedRoutePersistence.withCoordinatedAccess(root: root, lockName: "refresh-claim.lock") {
            if owner?.id == id { try FileManager.default.removeItem(at: file) }
        }
    }

    func release() {
        SharedStorageExecutor.enqueue { self.finish() }
    }

    // Give a concurrent producer a bounded head start, then consume its cache.
    static func acquire(_ work: Work, revision: Int? = nil, directory: URL? = nil) async -> Self? {
        let claim = await SharedStorageExecutor.run { begin(work, revision: revision, directory: directory) }
        guard claim == nil else { return claim }
        for _ in 0..<10 {
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { break }
            let busy = await SharedStorageExecutor.run {
                let root = directory ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetReachabilitySettings.suiteName)
                return Self(root: root, work: work, id: UUID()).owner != nil
            }
            if !busy { break }
        }
        return nil
    }
}

enum SharedTravelTimeEstimateCache {
    enum Mode: String, Codable, Sendable {
        case walking
        case driving
    }

    struct Estimate: Codable {
        let originId: Station.ID
        let sourceLatitude: Double
        let sourceLongitude: Double
        let minutes: Int
        let fetchedAt: Date
        var routeDistanceMeters: Double? = nil
        var requestStartedAt: Date? = nil

        var hasValidValues: Bool {
            (0...SharedCacheValidation.maximumTravelMinutes).contains(minutes)
                && SharedCacheValidation.coordinate(latitude: sourceLatitude, longitude: sourceLongitude)
                && SharedCacheValidation.date(fetchedAt)
                && requestStartedAt.map(SharedCacheValidation.date) != false
                && routeDistanceMeters.map { $0.isFinite && (0...1_000_000).contains($0) } != false
        }

        func isValid(for origin: Station, currentLocation: CLLocation,
                     mode: Mode? = nil, now: Date = Date()) -> Bool {
            let movementLimit: CLLocationDistance
            switch mode {
            case .walking: movementLimit = 50
            case .driving: movementLimit = 1_000
            case nil: movementLimit = 250
            }
            return hasValidValues && originId == origin.id
                && now >= fetchedAt && now < expirationDate(mode: mode, currentLocation: currentLocation)
                && sourceLocation.distance(from: currentLocation) < movementLimit
        }

        func expirationDate(mode: Mode?, currentLocation: CLLocation) -> Date {
            // A moving driver can reuse a recent route while its replacement is calculated,
            // but must never carry a displaced estimate for the stationary five-minute lifetime.
            let moving = mode == .driving && sourceLocation.distance(from: currentLocation) >= 100
            return fetchedAt.addingTimeInterval(moving ? 60 : 300)
        }

        func matchesRecentWidgetRequest(at now: Date, location: CLLocation) -> Bool {
            (0..<60).contains(now.timeIntervalSince(fetchedAt))
                && !(location.speed > 0.5 && location.timestamp > fetchedAt)
                && (0...50).contains(location.horizontalAccuracy)
                && sourceLocation.distance(from: location) < 25
        }

        func needsDrivingRefresh(currentLocation: CLLocation, now: Date) -> Bool {
            let age = now.timeIntervalSince(fetchedAt)
            return age >= 240 || (age >= 30 && sourceLocation.distance(from: currentLocation) >= 100)
        }

        private var sourceLocation: CLLocation {
            CLLocation(latitude: sourceLatitude, longitude: sourceLongitude)
        }
    }

    private static let suiteName = "group.com.rhome.patconext"
    private static let walkingKey = "cachedWalkingTravelTimeEstimate"
    private static let drivingKey = "cachedDrivingTravelTimeEstimate"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    @discardableResult
    static func save(mode: Mode, origin: Station, currentLocation: CLLocation, minutes: Int, fetchedAt: Date = Date(), routeDistanceMeters: Double? = nil,
                     requestStartedAt: Date? = nil, defaults suppliedDefaults: UserDefaults? = nil, directory: URL? = nil) -> Bool {
        let defaults = suppliedDefaults ?? self.defaults
        let root = directory ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName)
        guard let root else { return false }
        return (try? SharedRoutePersistence.withCoordinatedAccess(root: root, lockName: "travel-estimate.lock") {
            if let data = defaults.data(forKey: key(for: mode)),
               let existing = try? JSONDecoder().decode(Estimate.self, from: data) {
                if let requestStartedAt {
                    if (existing.requestStartedAt ?? existing.fetchedAt) > requestStartedAt { return false }
                } else if existing.fetchedAt > fetchedAt {
                    return false
                }
            }
            let estimate = Estimate(
                originId: origin.id,
                sourceLatitude: currentLocation.coordinate.latitude,
                sourceLongitude: currentLocation.coordinate.longitude,
                minutes: minutes,
                fetchedAt: fetchedAt,
                routeDistanceMeters: routeDistanceMeters,
                requestStartedAt: requestStartedAt
            )

            if estimate.hasValidValues, let data = try? JSONEncoder().encode(estimate) {
                defaults.set(data, forKey: key(for: mode))
                return true
            }
            return false
        }) ?? false
    }

    static func estimate(mode: Mode, origin: Station, currentLocation: CLLocation,
                         now: Date = Date(), defaults suppliedDefaults: UserDefaults? = nil,
                         onMiss: ((String) -> Void)? = nil) -> Estimate? {
        let defaults = suppliedDefaults ?? self.defaults
        guard let data = defaults.data(forKey: key(for: mode)) else {
            onMiss?("Missing")
            return nil
        }
        guard let estimate = try? JSONDecoder().decode(Estimate.self, from: data) else {
            onMiss?("Unreadable")
            return nil
        }
        guard estimate.isValid(for: origin, currentLocation: currentLocation, mode: mode, now: now) else {
            if !estimate.hasValidValues || now < estimate.fetchedAt { onMiss?("Invalid") }
            else if estimate.originId != origin.id { onMiss?("Different station") }
            else if now >= estimate.expirationDate(mode: mode, currentLocation: currentLocation) { onMiss?("Expired") }
            else { onMiss?("Location changed") }
            return nil
        }

        return estimate
    }

    @discardableResult
    static func clear(mode: Mode, ifNotNewerThan requestStartedAt: Date? = nil,
                      originId: Station.ID? = nil, defaults suppliedDefaults: UserDefaults? = nil,
                      directory: URL? = nil) -> Bool {
        let defaults = suppliedDefaults ?? self.defaults
        let root = directory ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName)
        guard let root else { return false }
        return (try? SharedRoutePersistence.withCoordinatedAccess(root: root, lockName: "travel-estimate.lock") {
            if let requestStartedAt {
                guard let data = defaults.data(forKey: key(for: mode)),
                      let existing = try? JSONDecoder().decode(Estimate.self, from: data),
                      originId == nil || existing.originId == originId,
                      existing.fetchedAt <= requestStartedAt,
                      (existing.requestStartedAt ?? existing.fetchedAt) <= requestStartedAt else { return false }
            }
            defaults.removeObject(forKey: key(for: mode))
            return true
        }) ?? false
    }

    private static func key(for mode: Mode) -> String {
        switch mode {
        case .walking:
            walkingKey
        case .driving:
            drivingKey
        }
    }
}

enum LockScreenRefreshFeedback {
    private struct Completion: Codable {
        let id: UUID
        var visibleUntil: Date?
    }

    private static let key = "lockScreenRefreshCompletion"
    private static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: "group.com.rhome.patconext") ?? .standard
    }

    static func recordCompletion(defaults: UserDefaults? = nil) {
        let completion = Completion(id: UUID(), visibleUntil: nil)
        if let data = try? JSONEncoder().encode(completion) {
            (defaults ?? sharedDefaults).set(data, forKey: key)
        }
    }

    static func visibleUntil(at now: Date, defaults: UserDefaults? = nil) -> Date? {
        let storage = defaults ?? sharedDefaults
        guard let data = storage.data(forKey: key),
              var completion = try? JSONDecoder().decode(Completion.self, from: data) else { return nil }
        if let end = completion.visibleUntil { return end > now ? end : nil }
        // Start the confirmation window when a timeline is prepared, not when the tap occurred.
        let end = now.addingTimeInterval(3)
        completion.visibleUntil = end
        if let encoded = try? JSONEncoder().encode(completion) { storage.set(encoded, forKey: key) }
        return end
    }
}

enum SharedWidgetReachabilityState {
    struct PendingRefresh: Codable, Equatable {
        let id: UUID
        let originId: Station.ID
        let mode: SharedReachabilityModeStore.Mode
    }

    private static let key = "widgetReachabilityPendingRefresh"
    private static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: "group.com.rhome.patconext") ?? .standard
    }

    static func pending(defaults: UserDefaults? = nil) -> PendingRefresh? {
        guard let data = (defaults ?? sharedDefaults).data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(PendingRefresh.self, from: data)
    }

    static func requireRefresh(originId: Station.ID, mode: SharedReachabilityModeStore.Mode,
                               defaults: UserDefaults? = nil) {
        let request = PendingRefresh(id: UUID(), originId: originId, mode: mode)
        guard let data = try? JSONEncoder().encode(request) else { return }
        (defaults ?? sharedDefaults).set(data, forKey: key)
    }

    static func needsFollowUpRefresh(after request: PendingRefresh?, defaults: UserDefaults? = nil) -> Bool {
        guard let current = pending(defaults: defaults) else { return false }
        return current.id != request?.id
    }

    static func reconcileMode(originId: Station.ID, mode: SharedReachabilityModeStore.Mode,
                              defaults: UserDefaults? = nil) {
        guard let request = pending(defaults: defaults), request.originId == originId,
              request.mode != mode else { return }
        requireRefresh(originId: originId, mode: mode, defaults: defaults)
    }

    static func blocksCatchability(originId: Station.ID, defaults: UserDefaults? = nil) -> Bool {
        pending(defaults: defaults)?.originId == originId
    }

    @discardableResult
    static func complete(_ request: PendingRefresh, defaults: UserDefaults? = nil) -> Bool {
        // A refresh for an earlier toggle must not unlock the newly selected mode.
        guard pending(defaults: defaults) == request else { return false }
        (defaults ?? sharedDefaults).removeObject(forKey: key)
        return true
    }

    @discardableResult
    static func completeIfReady(_ request: PendingRefresh, originId: Station.ID,
                                mode: SharedReachabilityModeStore.Mode?, hasFreshEstimate: Bool,
                                isAtStation: Bool, defaults: UserDefaults? = nil) -> Bool {
        guard request.originId == originId,
              isAtStation || (request.mode == mode && hasFreshEstimate) else { return false }
        return complete(request, defaults: defaults)
    }
}

enum SharedReachabilityModeStore {
    enum Mode: String, Codable {
        case walking
        case driving

        var stationTimeUnavailable: String {
            self == .driving ? "Drive time to station unavailable" : "Walk time to station unavailable"
        }
    }

    private struct Snapshot: Codable {
        let originId: Station.ID
        let mode: Mode
        let selectedAt: Date
        let isManual: Bool?
        var usesWalkingRoute: Bool? = nil
    }

    private static let suiteName = "group.com.rhome.patconext"
    private static let snapshotKey = "stickyReachabilityMode"
    private static let maxAge: TimeInterval = 3 * 60 * 60
    private static let atStationMeters = LocationGuidancePolicy.stationRadiusMeters
    private static let closeEnoughToWalkMeters = 0.75 * 1_609.34
    private static let farEnoughToDriveMeters = 1.25 * 1_609.34
    private static let reachabilityMaxDistanceMeters = 150 * 1_609.34

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    static func resolve(
        originId: Station.ID,
        distanceToStation: CLLocationDistance,
        minutesUntilDeparture: Int,
        defaultsToWalking: Bool = false,
        walkingEstimate: SharedTravelTimeEstimateCache.Estimate? = nil,
        now: Date = Date()
    ) -> Mode? {
        guard distanceToStation > atStationMeters,
              distanceToStation <= reachabilityMaxDistanceMeters else {
            return nil
        }

        let validEstimate = walkingEstimate.flatMap {
            $0.originId == originId && (0..<300).contains(now.timeIntervalSince($0.fetchedAt)) ? $0 : nil
        }
        let routeDistance = validEstimate?.routeDistanceMeters.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let decisionDistance = routeDistance ?? distanceToStation
        if let snapshot = snapshot(now: now), snapshot.originId == originId {
            if snapshot.isManual == true {
                return snapshot.mode
            }
            // Correct a provisional choice once routing arrives, then retain the
            // established mode across countdown ticks and temporary routing loss.
            if routeDistance == nil || snapshot.usesWalkingRoute == true {
                if snapshot.mode == .driving {
                    return .driving
                }
                if decisionDistance < farEnoughToDriveMeters {
                    return .walking
                }
            }
        }

        let mode = inferredMode(
            distanceToStation: decisionDistance,
            minutesUntilDeparture: minutesUntilDeparture,
            defaultsToWalking: defaultsToWalking,
            walkingMinutes: routeDistance == nil ? nil : validEstimate?.minutes
        )
        save(mode: mode, originId: originId, now: now, isManual: false, usesWalkingRoute: routeDistance != nil)
        return mode
    }

    static func save(
        mode: Mode,
        originId: Station.ID,
        now: Date = Date(),
        isManual: Bool = true,
        usesWalkingRoute: Bool = false
    ) {
        let snapshot = Snapshot(
            originId: originId,
            mode: mode,
            selectedAt: now,
            isManual: isManual,
            usesWalkingRoute: usesWalkingRoute
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: snapshotKey)
        SharedWidgetReachabilityState.reconcileMode(originId: originId, mode: mode)
    }

    static func savedMode(originId: Station.ID, at date: Date, preferences: UserDefaults? = nil) -> Mode? {
        guard let saved = snapshot(now: date, preferences: preferences), saved.originId == originId else { return nil }
        return saved.mode
    }

    static func isManual(originId: Station.ID) -> Bool {
        guard let snapshot = snapshot(now: Date()), snapshot.originId == originId else { return false }
        return snapshot.isManual == true
    }

    static func useAutomatic(originId: Station.ID) {
        guard let snapshot = snapshot(now: Date()), snapshot.originId == originId else { return }
        defaults.removeObject(forKey: snapshotKey)
    }

    static func shouldRequestWalkingEstimate(distance: Double, originId: Station.ID) -> Bool {
        guard distance > atStationMeters, distance <= reachabilityMaxDistanceMeters else { return false }
        return distance <= farEnoughToDriveMeters
            || (snapshot(now: Date()).map { $0.originId == originId && $0.isManual == true && $0.mode == .walking } ?? false)
    }

    static func needsWalkingProbe(origin: Station, location: CLLocation) -> Bool {
        let distance = location.distance(from: origin.location)
        guard distance > atStationMeters, distance <= farEnoughToDriveMeters else { return false }
        guard let stored = snapshot(now: Date()), stored.originId == origin.id else { return true }
        return stored.isManual != true && !(stored.usesWalkingRoute == true && stored.mode == .driving)
    }

    @discardableResult
    static func clearOnArrival(originId: Station.ID) -> Bool {
        guard let snapshot = snapshot(now: Date()), snapshot.originId == originId else {
            return false
        }

        defaults.removeObject(forKey: snapshotKey)
        return true
    }

    private static func snapshot(now: Date, preferences: UserDefaults? = nil) -> Snapshot? {
        let defaults = preferences ?? Self.defaults
        guard let data = defaults.data(forKey: snapshotKey),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else {
            defaults.removeObject(forKey: snapshotKey)
            return nil
        }

        if snapshot.isManual != true,
           now.timeIntervalSince(snapshot.selectedAt) > maxAge {
            defaults.removeObject(forKey: snapshotKey)
            return nil
        }

        return snapshot
    }

    private static func inferredMode(
        distanceToStation: CLLocationDistance,
        minutesUntilDeparture: Int,
        defaultsToWalking: Bool,
        walkingMinutes: Int? = nil
    ) -> Mode {
        if distanceToStation <= closeEnoughToWalkMeters {
            return .walking
        }

        if distanceToStation >= farEnoughToDriveMeters {
            return .driving
        }

        if defaultsToWalking {
            return .walking
        }

        let minutes = walkingMinutes ?? max(1, Int(ceil((distanceToStation / 1.25) / 60)))
        return minutesUntilDeparture - minutes - 2 >= 0 ? .walking : .driving
    }
}

enum SharedCurrentLocationCache {
    struct Snapshot: Codable, Equatable {
        let latitude: Double
        let longitude: Double
        let horizontalAccuracy: Double
        let timestamp: Date
        var speed: CLLocationSpeed? = nil

        var hasValidValues: Bool {
            SharedCacheValidation.coordinate(latitude: latitude, longitude: longitude)
                && horizontalAccuracy.isFinite && horizontalAccuracy >= 0
                && SharedCacheValidation.date(timestamp)
        }

        var location: CLLocation {
            CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                altitude: 0,
                horizontalAccuracy: horizontalAccuracy,
                verticalAccuracy: -1,
                course: -1,
                speed: speed.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? -1,
                timestamp: timestamp
            )
        }
    }

    private static let suiteName = "group.com.rhome.patconext"
    private static let locationKey = "cachedCurrentLocation"
    private static let freshLocationRequiredUntilKey = "freshLocationRequiredUntil"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    static func save(_ location: CLLocation) {
        guard LocationGuidancePolicy.isUsable(location, maxAge: 180),
              Self.location(maxAge: 180).map({ $0.timestamp <= location.timestamp }) ?? true else { return }
        let snapshot = Snapshot(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            horizontalAccuracy: location.horizontalAccuracy,
            timestamp: location.timestamp,
            speed: location.speed.isFinite && location.speed >= 0 ? location.speed : nil
        )

        if snapshot.hasValidValues, let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: locationKey)
            defaults.removeObject(forKey: freshLocationRequiredUntilKey)
        }
    }

    static func clear() {
        defaults.removeObject(forKey: locationKey)
    }

    static func requireFreshLocation(for duration: TimeInterval = 30) {
        defaults.set(Date().addingTimeInterval(duration), forKey: freshLocationRequiredUntilKey)
    }

    static var freshLocationRequired: Bool {
        guard let requiredUntil = defaults.object(forKey: freshLocationRequiredUntilKey) as? Date,
              requiredUntil > Date() else {
            defaults.removeObject(forKey: freshLocationRequiredUntilKey)
            return false
        }
        return true
    }

    static func location(maxAge: TimeInterval = 10 * 60) -> CLLocation? {
        guard let data = defaults.data(forKey: locationKey),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.hasValidValues,
              (0...max(0, maxAge)).contains(Date().timeIntervalSince(snapshot.timestamp)) else {
            return nil
        }

        return snapshot.location
    }

    static func automaticFix(at now: Date) -> CLLocation? {
        guard !freshLocationRequired, let fix = location(maxAge: 10),
              WidgetTimelinePolicy.reusableAutomaticFix(fix, now: now) else { return nil }
        return fix
    }
}

struct TravelEstimateRequestGate {
    private var latest: UUID?

    mutating func begin() -> UUID {
        let id = UUID()
        latest = id
        return id
    }

    func accepts(_ id: UUID) -> Bool { latest == id }
}

enum EarlierDeparturesPolicy {
    static let trackingGracePeriod: TimeInterval = 5 * 60

    static func earliestDeparture(at now: Date) -> Date {
        now.addingTimeInterval(-trackingGracePeriod)
    }

    static func visibleDepartures(_ departures: [Departure], isViewingToday: Bool, now: Date) -> [Departure] {
        departures.filter { shouldDisplay(departureDate: $0.departureDate, isViewingToday: isViewingToday, now: now) }
    }

    static func shouldDisplay(departureDate: Date, isViewingToday: Bool, now: Date) -> Bool {
        !isViewingToday || departureDate >= earliestDeparture(at: now)
    }

}
