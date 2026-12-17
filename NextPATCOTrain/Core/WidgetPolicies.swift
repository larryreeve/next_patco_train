import Combine
import CoreLocation
import Foundation
import Darwin
import WidgetKit
import os

struct InstalledWidgets: OptionSet, Sendable {
    let rawValue: Int
    static let home = Self(rawValue: 1)
    static let lock = Self(rawValue: 2)
    static let homeKind = "NextPATCOTrainWidget"
    static let lockKind = "NextPATCOLockScreenWidget"

    static func matching(_ kinds: [String]) -> Self {
        var result: Self = []
        if kinds.contains(homeKind) { result.insert(.home) }
        if kinds.contains(lockKind) { result.insert(.lock) }
        return result
    }

    private static let key = "widget.configuredKinds.v1"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: WidgetReachabilitySettings.suiteName) }
    private static let isExtension = Bundle.main.bundleURL.pathExtension == "appex"
    private static let hostChecked = OSAllocatedUnfairLock(initialState: false)
    private static var recorded: Self { Self(rawValue: defaults?.integer(forKey: key) ?? 0) }

    static func beginHostCheck() {
        hostChecked.withLock { $0 = false }
    }

    static var current: Self {
        #if os(iOS)
        // A widget may have been removed while the app was suspended.
        guard isExtension || hostChecked.withLock({ $0 }) else { return [] }
        return recorded
        #else
        return [.home, .lock]
        #endif
    }

    @discardableResult
    static func refresh() async -> Self {
        let answer = await RefreshDeadline<Self?>.wait(nanoseconds: 1_000_000_000) {
            await withCheckedContinuation { continuation in
                WidgetCenter.shared.getCurrentConfigurations { result in
                    continuation.resume(returning: try? matching(result.get().map(\.kind)))
                }
            }
        }
        guard let answer, let installed = answer else { return current }
        if installed != recorded {
            defaults?.set(installed.rawValue, forKey: key)
            if isExtension { WidgetPowerPolicy.signalApp() }
        }
        if !isExtension { hostChecked.withLock { $0 = true } }
        return installed
    }

    static func reload(_ requested: Self = [.home, .lock]) {
        let targets = current.intersection(requested)
        if targets == [.home, .lock] { WidgetCenter.shared.reloadAllTimelines() }
        else if targets == .home { WidgetCenter.shared.reloadTimelines(ofKind: homeKind) }
        else if targets == .lock { WidgetCenter.shared.reloadTimelines(ofKind: lockKind) }
    }
}

enum WidgetDepartureDay {
    static func groupLabel(for date: Date, previousDeparture: Date?, relativeTo reference: Date,
                           timeZone: TimeZone) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if let previousDeparture, calendar.isDate(date, inSameDayAs: previousDeparture) { return nil }
        return label(for: date, relativeTo: reference, timeZone: timeZone)
    }

    static func label(for date: Date, relativeTo reference: Date, timeZone: TimeZone) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if calendar.isDate(date, inSameDayAs: reference) { return nil }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: reference),
           calendar.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d"
        return formatter.string(from: date)
    }
}

enum WidgetReachabilitySettings {
    static let enabledKey = "widgetReachabilityEnabled"
    static let suiteName = "group.com.rhome.patconext"
    static var isEnabled: Bool {
        isEnabled(defaults: UserDefaults(suiteName: suiteName) ?? .standard)
    }
    static func isEnabled(defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) == nil ? true : defaults.bool(forKey: enabledKey)
    }
}

enum WidgetActionProgress {
    enum Kind: String, Codable { case reverse, mode, refresh }
    struct Ticket: Codable, Equatable {
        let id: UUID
        let kind: Kind
        let startedAt: Date
        let expiresAt: Date

        func isActive(at date: Date) -> Bool { date >= startedAt && date < expiresAt }

        func permitsWork(reserving seconds: TimeInterval = 0, at date: Date = Date()) -> Bool {
            isActive(at: date) && date.addingTimeInterval(max(0, seconds)) < expiresAt.addingTimeInterval(-6)
        }
    }

    private static func locked<T>(directory: URL?, body: (URL) -> T?) -> T? {
        guard let root = directory ?? FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: WidgetReachabilitySettings.suiteName) else { return nil }
        return try? SharedRoutePersistence.withCoordinatedAccess(root: root, lockName: "widget-action.lock") {
            body(root.appendingPathComponent("widget-action.json"))
        }
    }

    private static func read(_ file: URL) -> Ticket? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Ticket.self, from: $0) }
    }

    static func current(now: Date = Date(), directory: URL? = nil) -> Ticket? {
        locked(directory: directory) { file in
            guard let ticket = read(file), ticket.isActive(at: now) else { return nil }
            return ticket
        }
    }

    static func begin(_ kind: Kind, now: Date? = nil, directory: URL? = nil) -> Ticket? {
        locked(directory: directory) { file in
            // Sample after acquiring the lock: another process may have just started work.
            let now = now ?? Date()
            if let active = read(file), active.isActive(at: now) {
                // A suspended refresh may never run its cleanup. Only replace a refresh.
                guard kind == .refresh, active.kind == .refresh,
                      now.timeIntervalSince(active.startedAt) >= 4 else { return nil }
            }
            let ticket = Ticket(id: UUID(), kind: kind, startedAt: now, expiresAt: now.addingTimeInterval(30))
            do {
                try JSONEncoder().encode(ticket).write(to: file, options: .atomic)
                if kind == .refresh { try? FileManager.default.removeItem(at: file.appendingPathExtension("maps")) }
                return ticket
            } catch { return nil }
        }
    }

    static func isCurrentPresentation(ticketID: UUID?, kind: Kind?, now: Date = Date(),
                                      directory: URL? = nil) -> Bool {
        let active = current(now: now, directory: directory)
        return active?.id == ticketID && active?.kind == kind
    }

    // A second press can arrive while the first fix is being saved. Wait for
    // ownership, including the four-second takeover window for a stalled refresh.
    static func beginRefresh(directory: URL? = nil) async -> Ticket? {
        let deadline = ContinuousClock.now + .milliseconds(4500)
        while !Task.isCancelled {
            if let ticket = begin(.refresh, directory: directory) { return ticket }
            guard ContinuousClock.now < deadline else { return nil }
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { return nil }
        }
        return nil
    }

    struct TravelRequest: Codable, Equatable, Sendable {
        let id: UUID
        let revision: Int
        let startedAt: Date
        let locationTimestamp: Date

        // Use a fixed retry date, not a rolling delay on every failed provider run.
        func mapsRetryDate(now: Date, refreshed: Bool) -> Date? {
            let retry = startedAt.addingTimeInterval(60)
            guard !refreshed, now >= startedAt, now < retry else { return nil }
            return retry
        }

        func matches(revision: Int?, locationTimestamp: Date?) -> Bool {
            guard revision == self.revision, let locationTimestamp else { return false }
            // A round trip through shared storage can lose sub-millisecond precision.
            return locationTimestamp.timeIntervalSince(self.locationTimestamp) >= -0.001
        }
    }

    @discardableResult
    static func requestTravelRefresh(_ ticket: Ticket, revision: Int, locationTimestamp: Date,
                                     directory: URL? = nil) -> Bool {
        locked(directory: directory) { file in
            guard ticket.kind == .refresh, read(file)?.id == ticket.id else { return false }
            let request = TravelRequest(id: ticket.id, revision: revision, startedAt: ticket.startedAt,
                                        locationTimestamp: locationTimestamp)
            do {
                try JSONEncoder().encode(request).write(to: file.appendingPathExtension("maps"), options: .atomic)
                return true
            } catch { return false }
        } ?? false
    }

    // Reading the request is not an acknowledgement: preparation can be interrupted
    // after acquiring a fix but before returning a usable timeline.
    static func pendingTravelRefresh(revision: Int?, locationTimestamp: Date?, now: Date = Date(),
                                     directory: URL? = nil) -> TravelRequest? {
        locked(directory: directory) { file in
            let path = file.appendingPathExtension("maps")
            guard read(file)?.isActive(at: now) != true,
                  let data = try? Data(contentsOf: path) else { return nil }
            guard let request = try? JSONDecoder().decode(TravelRequest.self, from: data),
                  (0...180).contains(now.timeIntervalSince(request.startedAt)),
                  revision == nil || revision == request.revision else {
                try? FileManager.default.removeItem(at: path)
                return nil
            }
            return request.matches(revision: revision, locationTimestamp: locationTimestamp) ? request : nil
        }
    }

    static func completeTravelRefresh(_ request: TravelRequest, directory: URL? = nil) -> Bool {
        locked(directory: directory) { file in
            let path = file.appendingPathExtension("maps")
            guard let data = try? Data(contentsOf: path),
                  let current = try? JSONDecoder().decode(TravelRequest.self, from: data),
                  current.id == request.id else { return false }
            do { try FileManager.default.removeItem(at: path); return true }
            catch { return false }
        } ?? false
    }

    static func finish(_ ticket: Ticket, directory: URL? = nil) {
        let _: Bool? = locked(directory: directory) { file in
            guard read(file)?.id == ticket.id else { return false }
            do { try FileManager.default.removeItem(at: file); return true }
            catch { return false }
        }
    }
}

enum WidgetRouteRecovery {
    // Read only: a damaged route file must not be replaced with a guessed journey.
    static func savedStations(in store: PATCOScheduleStore, defaults: UserDefaults? = nil)
        -> (origin: Station, destination: Station)? {
        guard let prefs = defaults ?? UserDefaults(suiteName: WidgetReachabilitySettings.suiteName),
              let from = prefs.string(forKey: "defaultOriginStationId"),
              let to = prefs.string(forKey: "defaultDestinationStationId"), from != to,
              let origin = store.station(for: from), let destination = store.station(for: to)
        else { return nil }
        return (origin, destination)
    }

    static func upcoming(_ departures: [Departure], at date: Date) -> [Departure] {
        Array(departures.lazy.filter { $0.departureDate >= date && !$0.isRemovedBySpecialSchedule }.prefix(10))
    }
}

// Timeline entries live for a full service day. Do not retain each trip's
// stop list, stations, and schedule adjustments for every visible row.
struct WidgetDepartureRow: Identifiable, Sendable, Equatable {
    let id: UUID
    let departureDate: Date
    let arrivalDate: Date
    let serviceDate: Date

    init(_ departure: Departure) {
        id = departure.id
        departureDate = departure.departureDate
        arrivalDate = departure.arrivalDate
        serviceDate = departure.serviceDate
    }
}

enum WidgetDepartureSelection {
    // Row selection outlives the recommendation badge while estimates are still usable.
    static func displayAnchor<T: Identifiable, Status: Equatable>(
        _ departures: [T], statuses: [T.ID: Status], comfortable: Status, tight: Status
    ) -> T.ID? {
        departures.first { statuses[$0.id] == comfortable }?.id
            ?? departures.first { statuses[$0.id] == tight }?.id
    }

    static func timelinePayload<T: Identifiable>(_ departures: [T], isRecommended: (T) -> Bool) -> [T] {
        // Retain the train after the anchor even when it is last on the large widget.
        guard let index = departures.firstIndex(where: isRecommended) else { return Array(departures.prefix(10)) }
        let recommendedWindow = departures.dropFirst(max(0, index - 1)).prefix(10)
        let ids = Set(departures.prefix(10).map(\.id) + recommendedWindow.map(\.id))
        return departures.filter { ids.contains($0.id) }
    }

    static func select<T>(_ departures: [T], limit: Int) -> [T] {
        guard limit > 0 else { return [] }
        return Array(departures.prefix(limit))
    }

    static func prioritized<T>(_ departures: [T], limit: Int,
                               isRecommended: (T) -> Bool) -> [T] {
        guard limit > 0 else { return [] }
        guard let index = departures.firstIndex(where: isRecommended) else {
            return select(departures, limit: limit)
        }
        // Keep a consecutive window so the train just before the recommendation is never skipped.
        let start = index < limit ? 0 : (limit > 1 ? index - 1 : index)
        return Array(departures[start...].prefix(limit))
    }
}

// Keep a reference fix until progress exceeds GPS uncertainty, even on a slow walk.
struct WidgetApproachMonitor {
    enum Change: String {
        case began = "Approaching origin"
        case progress = "Progress toward origin"
        case entered = "Reached origin"
        case exited = "Left origin"
        case recommendation = "Recommended train changed"
    }

    private var revision: Int?
    private var reference: CLLocation?
    private var lastObservation: Date?
    private var lastProgress: Date?
    private var inside = false

    mutating func observe(_ fix: CLLocation, origin: CLLocation, revision: Int,
                          driving: Bool, now: Date) -> Change? {
        guard LocationGuidancePolicy.isUsable(fix, maxAge: LocationThresholds.Guidance.stationSelectionAge,
                                              now: now) else { return nil }
        if self.revision != revision {
            self = Self()
            self.revision = revision
        }
        if let lastObservation, lastObservation >= fix.timestamp { return nil }
        lastObservation = fix.timestamp
        if LocationGuidancePolicy.isAtStation(fix, station: origin, now: now) {
            defer { inside = true; reference = fix; lastProgress = nil }
            return inside ? nil : .entered
        }
        guard LocationGuidancePolicy.hasLeftStation(fix, station: origin, now: now) else { return nil }
        if inside {
            inside = false
            reference = fix
            return .exited
        }
        guard WidgetTimelinePolicy.withinStationApproach(fix, origin: origin, driving: driving),
              let previous = reference, LocationGuidancePolicy.isUsable(previous, maxAge: 180, now: now) else {
            reference = fix
            lastProgress = nil
            return nil
        }
        let gain = previous.distance(from: origin) - fix.distance(from: origin)
        let uncertainty = max(15, previous.horizontalAccuracy + fix.horizontalAccuracy)
        if gain < -uncertainty {
            reference = fix
            lastProgress = nil
            return nil
        }
        guard WidgetTimelinePolicy.isApproaching(fix, since: previous, origin: origin, driving: driving, now: now) else { return nil }
        if let lastProgress {
            let elapsed = now.timeIntervalSince(lastProgress)
            guard elapsed >= WidgetTimelinePolicy.movingRefreshInterval
                    || (elapsed >= 30 && gain >= (driving ? 400 : 75)) else { return nil }
        }
        let first = lastProgress == nil
        lastProgress = now
        reference = fix
        return first ? .began : .progress
    }
}

struct WidgetPowerPolicy {
    enum Usage: String { case normal, reduced, dormant }
    let usage: Usage
    let tracking: Bool
    let lowPower: Bool
    let recentInteraction: Bool
    private static let interactionKey = "widget.lastRiderInteraction"
    private static let approachKey = "widget.lastConfirmedApproach"
    static let activitySignal = "com.rhome.patconext.widget.riderActivity"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: WidgetReachabilitySettings.suiteName) }

    init(now: Date, lastActivity: Date?, tracking: Bool, lowPower: Bool) {
        let age = lastActivity.map { now.timeIntervalSince($0) } ?? .infinity
        self.tracking = tracking
        self.lowPower = lowPower
        recentInteraction = (0..<900).contains(age)
        usage = tracking || (0..<(7 * 86400)).contains(age) ? .normal
            : (0..<(30 * 86400)).contains(age) ? .reduced : .dormant
    }

    static func current(at now: Date = Date()) -> Self {
        let history = [interactionKey, approachKey].compactMap { defaults?.object(forKey: $0) as? Date }
        let tracking = (SharedJourneyTracking.deadline ?? .distantPast) > now
            || SharedRouteCoordinator.current()?.journey?.isActive(at: now) == true
        return Self(now: now, lastActivity: history.filter { $0 <= now }.max(),
                    tracking: tracking, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    static func interacted(fromWidget: Bool = false) {
        defaults?.set(Date(), forKey: interactionKey)
        if fromWidget { signalApp() }
    }

    static func approached(at date: Date) {
        guard let defaults else { return }
        let previous = defaults.object(forKey: approachKey) as? Date ?? .distantPast
        guard date.timeIntervalSince(previous) >= 60 else { return }
        defaults.set(date, forKey: approachKey)
        if date.timeIntervalSince(previous) >= 86400 { signalApp() }
    }

    // A running host can re-evaluate registration; no location is sent, and
    // a suspended app reads the same timestamps on its next activation.
    fileprivate static func signalApp() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(activitySignal as CFString), nil, nil, true)
    }

    var conserve: Bool { !tracking && !recentInteraction && (usage != .normal || lowPower) }

    func monitorApproach(installed: Bool, authorized: Bool, enabled: Bool) -> Bool {
        installed && authorized && enabled && usage != .dormant
    }

    func routineInterval(approaching: Bool, atStation: Bool, imminent: Bool) -> TimeInterval? {
        guard conserve, !approaching, !atStation else { return nil }
        if usage != .normal { return 1800 }
        return imminent ? nil : 900
    }
}

enum WidgetCommutePattern {
    private static let key = "widget.approachHours.v1"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: WidgetReachabilitySettings.suiteName) }

    // Store only distinct local hours of observed travel, never routes or coordinates.
    static func record(at date: Date) {
        let calendar = PATCOClock.calendar
        guard let defaults, let hour = calendar.dateInterval(of: .hour, for: date)?.start else { return }
        let history = defaults.array(forKey: key) as? [Date] ?? []
        guard !history.contains(hour) else { return }
        let recent = history.filter { (0...28 * 86400).contains(hour.timeIntervalSince($0)) }
        defaults.set(recent + [hour], forKey: key)
    }

    static func clear() { defaults?.removeObject(forKey: key) }

    static func expected(at date: Date) -> Bool {
        let calendar = PATCOClock.calendar
        let hour = calendar.component(.hour, from: date)
        let weekend = calendar.isDateInWeekend(date)
        var days = Set<Date>()
        for sample in defaults?.array(forKey: key) as? [Date] ?? [] {
            guard (0...28 * 86400).contains(date.timeIntervalSince(sample)),
                  calendar.isDateInWeekend(sample) == weekend else { continue }
            let delta = (calendar.component(.hour, from: sample) - hour + 24) % 24
            if delta <= 1 { days.insert(calendar.startOfDay(for: sample)) }
        }
        return days.count >= 2
    }
}

enum WidgetTimelinePolicy {
    static let movingRefreshInterval: TimeInterval = 60
    static let scheduleReloadReason = "Schedule or verification status changed"
    private static let scheduleReloadKey = "widget.scheduleOnlyReload"

    static func markReload(scheduleOnly: Bool) {
        UserDefaults(suiteName: WidgetReachabilitySettings.suiteName)?
            .set(scheduleOnly ? Date() : nil, forKey: scheduleReloadKey)
    }

    static func recentScheduleReload(at now: Date) -> Bool {
        guard let stamp = UserDefaults(suiteName: WidgetReachabilitySettings.suiteName)?
            .object(forKey: scheduleReloadKey) as? Date else { return false }
        return (0..<30).contains(now.timeIntervalSince(stamp))
    }

    static func reusableAutomaticFix(_ fix: CLLocation, now: Date) -> Bool {
        LocationGuidancePolicy.isUsable(fix, maxAge: fix.speed > 0.5 ? 5 : 10, now: now)
            && fix.horizontalAccuracy <= 50
    }

    static func stationRecheck(revision: Int, confirmed: Bool, left: Bool, now: Date,
                               defaults: UserDefaults) -> Bool {
        let key = "widgetStationRecheck"
        if left { defaults.removeObject(forKey: key) }
        guard confirmed else { return false }
        if let previous = defaults.dictionary(forKey: key), previous["revision"] as? Int == revision,
           let start = previous["at"] as? Date, (0..<900).contains(now.timeIntervalSince(start)) {
            // Preserve the first request across duplicate timeline preparations.
            return now.timeIntervalSince(start) < 30
        }
        defaults.set(["at": now, "revision": revision], forKey: key)
        return true
    }

    static func withinStationApproach(_ location: CLLocation?, origin: CLLocation?, driving: Bool) -> Bool {
        guard let location, let origin else { return false }
        let distance = location.distance(from: origin)
        let radius = (driving ? 15.0 : 1.25) * 1_609.34
        return distance > LocationGuidancePolicy.stationRadiusMeters && distance <= radius
    }

    // Movement invalidates stationary guidance in any direction. Only progress
    // toward the origin earns an accelerated refresh.
    static func isApproaching(_ fix: CLLocation, since previous: CLLocation?, origin: CLLocation,
                              driving: Bool, now: Date) -> Bool {
        guard withinStationApproach(fix, origin: origin, driving: driving),
              isMoving(fix, since: previous, now: now) else { return false }
        if let previous, fix.timestamp > previous.timestamp,
           LocationGuidancePolicy.isUsable(previous, maxAge: 180, now: now) {
            let gain = previous.distance(from: origin) - fix.distance(from: origin)
            return gain > max(15, previous.horizontalAccuracy + fix.horizontalAccuracy)
        }
        // Widget runs can be too far apart for a reliable distance comparison.
        guard fix.horizontalAccuracy <= 50, fix.speedAccuracy >= 0, fix.speed - fix.speedAccuracy > 0.5,
              (0..<360).contains(fix.course), (0...20).contains(fix.courseAccuracy),
              let bearing = LocationDiagnosticEvidence.bearing(from: fix.coordinate, to: origin.coordinate) else { return false }
        return cos((bearing - fix.course) * .pi / 180) >= 0.5
    }

    static func isMoving(_ location: CLLocation, since previous: CLLocation?, now: Date) -> Bool {
        guard LocationGuidancePolicy.isUsable(location, maxAge: 180, now: now) else { return false }
        if location.speed > 0.5 { return true }
        guard let previous, location.timestamp > previous.timestamp,
              LocationGuidancePolicy.isUsable(previous, maxAge: 180, now: now) else { return false }
        return location.distance(from: previous) > max(25, location.horizontalAccuracy + previous.horizontalAccuracy)
    }

    static func leaveByMessage(deadline: Date, guidanceTimestamp: Date, at date: Date) -> String? {
        let age = date.timeIntervalSince(guidanceTimestamp)
        guard (0..<300).contains(age), deadline >= date else { return nil }
        if deadline.timeIntervalSince(date) <= 60 { return "Leave now" }
        return "Leave by \(PATCOClock.timeText(deadline))"
    }

    static func interactiveEntryDates(now: Date, departures: [Date], expirations: [Date]) -> [Date] {
        let dates = entryDates(now: now, departures: departures)
        let end = now.addingTimeInterval(WidgetPreparationPolicy.timelineLifetime)
        return Array(Set(dates + expirations.filter { $0 > now && $0 <= end })).sorted()
    }

    static func shouldAttemptLocation(lastAttempt: Date?, now: Date, manual: Bool,
                                      lastSuccessfulLocation: Date? = nil) -> Bool {
        guard !manual, let lastAttempt else { return true }
        let elapsed = now.timeIntervalSince(lastAttempt)
        // Bound automatic retries even when WidgetKit invokes multiple timelines close together.
        let succeeded = lastSuccessfulLocation.map { $0 >= lastAttempt && $0 <= now } ?? false
        return elapsed < 0 || elapsed >= (succeeded ? 180 : 300)
    }

    static func unconfirmedTimesByDay(schedules: [PATCOSpecialSchedule], dates: [Date]) -> [Date: Bool] {
        let days = Set(dates.map { PATCOClock.calendar.startOfDay(for: $0) })
        return Dictionary(uniqueKeysWithValues: days.map { day in
            (day, schedules.contains { $0.hasUnconfirmedTimes(on: day) })
        })
    }

    static func hasUsableGuidance(location: CLLocation?, at date: Date) -> Bool {
        location.map { LocationGuidancePolicy.isUsable($0, maxAge: 180, now: date) } ?? false
    }

    static func lockScreenRefresh(now: Date, trackingDeadline: Date?, hasActiveTrip: Bool) -> Date {
        let tracking = trackingDeadline.map { $0 > now && $0.timeIntervalSince(now) <= 7200 } ?? false
        return now.addingTimeInterval(tracking || hasActiveTrip ? 600 : 1800)
    }
    static func nextRefresh(now: Date, hasService: Bool, hasGuidance: Bool, locationTimestamp: Date?,
                            estimateTimestamp: Date? = nil,
                            reachabilityEnabled: Bool = true, moving: Bool = false,
                            leaveBy: Date? = nil, confirmStation: Bool = false,
                            atStation: Bool = false, departure: Date? = nil,
                            commute: Bool = false, stationary: Bool = false) -> (date: Date, reason: String) {
        guard hasService else { return (now.addingTimeInterval(1800), "No upcoming service") }
        // Guidance expires in precomputed entries, not through a budgeted provider reload.
        // Repeated 1-5 minute requests can exhaust the daily WidgetKit refresh budget.
        if reachabilityEnabled {
            if confirmStation {
                return (now.addingTimeInterval(60), "Confirm station presence")
            }
            if atStation, let departure {
                return (min(now.addingTimeInterval(900), max(now.addingTimeInterval(60),
                    departure.addingTimeInterval(1))), "At station; next departure")
            }
            if moving, let locationTimestamp, (0..<180).contains(now.timeIntervalSince(locationTimestamp)) {
                return (now.addingTimeInterval(movingRefreshInterval), "Movement detected; refresh in one minute")
            }
            guard hasGuidance else {
                return (now.addingTimeInterval(300), "Missing travel guidance; retry in five minutes")
            }
            if let leaveBy, (0...900).contains(leaveBy.timeIntervalSince(now)) {
                return (now.addingTimeInterval(300), "Upcoming leave time")
            }
            if commute { return (now.addingTimeInterval(300), "Learned commute window") }
            if stationary && PATCOClock.calendar.component(.hour, from: now) < 5,
               (leaveBy ?? departure ?? .distantFuture).timeIntervalSince(now) > 1800 {
                let next = (leaveBy ?? departure)?.addingTimeInterval(-900) ?? .distantFuture
                return (min(now.addingTimeInterval(1800), next), "Quiet overnight period")
            }
            let next = leaveBy.map { min(now.addingTimeInterval(900), $0.addingTimeInterval(-900)) }
            return (max(now.addingTimeInterval(300), next ?? now.addingTimeInterval(900)), "Travel guidance refresh; guidance expires in timeline")
        }
        return (now.addingTimeInterval(1800), "Routine schedule refresh; guidance expires in timeline")
    }
    static func entryDates(now: Date, departures: [Date], guidanceExpiration: Date? = nil) -> [Date] {
        let end = now.addingTimeInterval(24 * 60 * 60)
        let changes = departures.map { $0.addingTimeInterval(1) }.filter { $0 > now && $0 <= end }
        let earlyUpdates = (0...15).map { now.addingTimeInterval(Double($0 * 60)) }
        let fallbackUpdates = (1...24).map { now.addingTimeInterval(Double($0 * 3600)) }
        let expiry = guidanceExpiration.map { $0 > now && $0 <= end ? [$0] : [] } ?? []
        let calendar = PATCOClock.calendar
        let startOfDay = calendar.startOfDay(for: now)
        let midnights = (1...2).compactMap { calendar.date(byAdding: .day, value: $0, to: startOfDay) }
            .filter { $0 > now && $0 <= end }
        return Array(Set(changes + earlyUpdates + fallbackUpdates + expiry + midnights)).sorted()
    }
}

// A reload from a tap can overlap WidgetKit's own reload. Only one producer
// should own the recovery marker and publish shared guidance at a time.
actor WidgetPreparationQueue<Key: Equatable & Sendable, Value: Sendable> {
    typealias Prepare = @Sendable () async -> Value
    private var active: (key: Key, task: Task<Value, Never>)?
    private var next: (key: Key, prepare: Prepare, task: Task<Value, Never>)?

    func enqueue(key: Key, prepare: @escaping Prepare) -> Task<Value, Never> {
        if let next {
            // While Maps is outstanding, keep just one follow-up for the newest
            // state. All waiting callers receive that same up-to-date result.
            if next.key != key { self.next = (key, prepare, next.task) }
            return next.task
        }
        if let active {
            if active.key == key { return active.task }
            let task = Task {
                _ = await active.task.value
                // Only this task consumes the pending slot.
                guard let work = next else { return await prepare() }
                self.active = (work.key, work.task)
                next = nil
                return await run(work.prepare)
            }
            next = (key, prepare, task)
            return task
        }
        let task = Task { await run(prepare) }
        active = (key, task)
        return task
    }

    private func run(_ prepare: Prepare) async -> Value {
        defer { active = nil }
        return await prepare()
    }
}

enum WidgetPreparationPolicy {
    static let optionalWorkBudget: TimeInterval = 12

    // The action owns GPS and Maps. Rebuild only when the action did not publish
    // a matching result, or the app supplied a newer location in the meantime.
    enum Work: Equatable {
        case local, repair, regular

        var checksSchedule: Bool { self == .regular }
    }

    static func work(recovering: Bool, actionInProgress: Bool, recent: SharedTripState.Snapshot?,
                     location: CLLocation?, request: WidgetActionProgress.TravelRequest?,
                     pendingMode: Bool, now: Date) -> Work {
        guard !recovering, !actionInProgress else { return .local }
        guard let recent else { return request == nil ? .regular : .repair }
        if let request, let guidance = recent.guidance,
           request.matches(revision: recent.routeRevision, locationTimestamp: guidance.location.timestamp),
           recent.preparedAt >= request.startedAt,
           let location, guidance.location.timestamp.timeIntervalSince(location.timestamp) >= -0.001 {
            // Even an unsuccessful directions call must return a usable timetable
            // immediately. The outstanding request has a bounded retry date.
            return .local
        }
        return needsInteractiveUpdate(location: location, guidance: recent.guidance,
            pendingMode: pendingMode || request != nil, recovering: recovering, now: now) ? .repair : .local
    }

    // A matching route revision alone does not mean its guidance reflects the latest fix.
    static func needsInteractiveUpdate(location: CLLocation?, guidance: SharedTripState.Guidance?,
                                       pendingMode: Bool, recovering: Bool, now: Date) -> Bool {
        guard !recovering, let location,
              LocationGuidancePolicy.isUsable(location, maxAge: 180, now: now) else { return false }
        guard let guidance else { return true }
        if location.timestamp < guidance.location.timestamp { return false }
        if pendingMode || location.timestamp > guidance.location.timestamp { return true }
        if guidance.estimateSource == "At station" && now < guidance.expirationDate { return false }
        return !guidance.hasFreshMapsEstimate(at: now)
    }
    static let mapsTimeout: TimeInterval = 4
    static let timelineLifetime: TimeInterval = 24 * 60 * 60

    static func canStartMaps(deadline: Date?, now: Date = Date()) -> Bool {
        deadline.map { $0.timeIntervalSince(now) >= mapsTimeout } ?? true
    }

    static func requiresRefresh(preparedAt: Date, entryDate: Date) -> Bool {
        entryDate.timeIntervalSince(preparedAt) >= timelineLifetime
    }
}

/// Tracks preparation, not rendering: WidgetKit does not acknowledge an on-screen redraw.
struct WidgetTimelineRecovery {
    let kind: String
    let build: String
    let defaults: UserDefaults

    struct Attempt {
        let id: String
        let useCachedData: Bool
    }

    init(kind: String, build: String? = nil, defaults: UserDefaults? = nil) {
        self.kind = kind
        self.build = build ?? "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown").\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")"
        self.defaults = defaults ?? UserDefaults(suiteName: WidgetReachabilitySettings.suiteName) ?? .standard
    }

    private var preparedKey: String { "widgetRecovery.\(kind).preparedBuild" }
    private var attemptKey: String { "widgetRecovery.\(kind).pendingAttempt" }

    func begin() -> Attempt {
        let useCachedData = defaults.string(forKey: preparedKey) != build
            || defaults.string(forKey: attemptKey) != nil
        let attempt = Attempt(id: UUID().uuidString, useCachedData: useCachedData)
        defaults.set(attempt.id, forKey: attemptKey)
        return attempt
    }

    func complete(_ attempt: Attempt) {
        // A superseded completion must not clear a newer, unfinished request.
        guard defaults.string(forKey: attemptKey) == attempt.id else { return }
        defaults.set(build, forKey: preparedKey)
        defaults.removeObject(forKey: attemptKey)
    }
}

enum ScheduledDeparturePresentation {
    static func staleDate(departureDate: Date, arrivalDate: Date, now: Date = Date()) -> Date {
        now < departureDate ? departureDate : ScheduledTripExpiration.deadline(arrivalDate: arrivalDate)
    }

    static func hasDeparted(departureDate: Date, isStale: Bool, now: Date = Date()) -> Bool {
        isStale || now >= departureDate
    }
}

enum SharedWidgetRouteMemory {
    static func returnDestination(arrivingAt: String, currentOrigin: String, savedOrigin: String?, savedDestination: String?) -> String {
        if arrivingAt == savedDestination, let savedOrigin { return savedOrigin }
        if arrivingAt == savedOrigin, let savedDestination { return savedDestination }
        return currentOrigin
    }

}
