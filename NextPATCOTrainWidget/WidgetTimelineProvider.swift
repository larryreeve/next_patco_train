import ActivityKit
import CoreLocation
import MapKit
import SwiftUI
import WidgetKit
import AppIntents

struct ConfigurationAppIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Next PATCO Train"
    static let description = IntentDescription("Shows upcoming scheduled PATCO trains.")
}

struct PATCOTrainEntry: TimelineEntry, Equatable {
    var date: Date
    let refreshedAt: Date
    let departures: [WidgetDepartureRow]
    let catchStatuses: [UUID: WidgetCatchStatus]
    let routeTitle: String
    var fullRouteTitle: String? = nil
    let specialScheduleTitle: String?
    let timeZone: TimeZone
    let originId: Station.ID?
    var originName: String? = nil
    var permissionRequired = false
    var mapsUnavailable = false
    var reachabilityMode: SharedReachabilityModeStore.Mode?
    let scheduleExpired: Bool
    let locationTimestamp: Date?
    let locationFreshness: WidgetLocationFreshness
    let locationRequestFailed: Bool
    var hasUnconfirmedTimes = false
    var isAtStation: Bool = false
    var lastAtOrigin: Date? = nil
    var stationConfirmationExpired = false
    var leaveByDates: [UUID: Date] = [:]
    var routeRevision: Int? = nil
    var routeUpdating = false
    var workingAction: WidgetActionProgress.Kind? = nil
    var workingActionID: UUID? = nil
    var refreshRequired = false
    var savedTimetableOnly = false
    var scheduleUnverified = false
    var serviceEndedToday = false
    var specialScheduleRevision: String? = nil
    var scheduleStatus: String? = nil
    var schedulePDFURL: URL? = nil
    var verificationRevision: String? = nil
    var manualLocationTime: Date? = nil
    var scheduleRefreshSucceeded: Bool? = nil
    var guidanceExpired = false
    var guidanceTimestamp: Date? = nil
    var recommendationExpiry: Date? = nil
    var estimateUpdatedAt: Date? = nil
    enum RefreshOutcome: String {
        case fresh = "New Maps estimate"
        case cached = "Cached or approximate estimate"
        case unavailable = "No usable estimate"
    }
    var refreshOutcome: RefreshOutcome? = nil

    func hasCurrentCatchability(enabled: Bool, pendingOriginId: Station.ID?) -> Bool {
        enabled && !guidanceExpired && locationFreshness == .fresh && !isAtStation
            && !(originId != nil && pendingOriginId == originId)
    }

    var firstComfortableID: UUID? {
        guard !isAtStation else { return nil }
        return SharedTripState.firstRecommended(in: departures, at: date, expiry: recommendationExpiry) {
            catchStatuses[$0.id] == .reachable
        }?.id
    }
}

enum WidgetLocationFreshness {
    case fresh
    case recent
    case unavailable
}

struct NextPATCOTrainWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PATCOTrainEntry {
        PATCOTrainEntry(
            date: Date(),
            refreshedAt: Date(),
            departures: [],
            catchStatuses: [:],
            routeTitle: "Ashland to Locust",
            specialScheduleTitle: "Special schedule",
            timeZone: TimeZone(identifier: "America/New_York") ?? .current,
            originId: nil,
            reachabilityMode: nil,
            scheduleExpired: false,
            locationTimestamp: nil,
            locationFreshness: .unavailable,
            locationRequestFailed: false
        )
    }

    func snapshot(for configuration: ConfigurationAppIntent, in context: Context) async -> PATCOTrainEntry {
        let now = Date()
        let settings = EntryContext()
        let location = WidgetRefreshState.cachedLocation(allowed: settings.guidanceAllowed)
        let route = SharedRouteCoordinator.current()
        let candidate = SharedTripState.current()
        let shared = candidate?.routeRevision == route?.revision ? candidate?.forHomeDisplay(at: now) : nil
        let dates = (-1...1).compactMap { patcoCalendar.date(byAdding: .day, value: $0, to: now) }
        let snapshot = SharedSpecialScheduleCache.snapshot()
        let schedules = snapshot.schedules(for: dates, calendar: patcoCalendar)
        let store = PATCOScheduleStore()
        store.applySpecialSchedules(schedules)
        let saved = route == nil ? WidgetRouteRecovery.savedStations(in: store) : nil
        return makeEntry(at: now, refreshedAt: now, specialSchedules: schedules, currentLocation: location,
                         loadedStore: store,
                         resolvedRoute: (saved?.origin ?? route.flatMap { store.station(for: $0.originId) },
                                         saved?.destination ?? route.flatMap { store.station(for: $0.destinationId) }),
                         sharedTrip: shared, scheduleSnapshot: snapshot, context: settings)
    }

    private struct HomeTimelineKey: Equatable, Sendable {
        let route = SharedRouteCoordinator.current()?.revision
        let action = WidgetActionProgress.current()?.id
        let lastCompletion = WidgetRefreshState.actionCompletedAt
        let manual = WidgetRefreshState.latestRefreshID
        let mode = SharedWidgetReachabilityState.pending()?.id
        let allowed = WidgetRefreshState.guidanceAllowed
        let location: Date?

        init() {
            location = WidgetRefreshState.cachedLocation(allowed: allowed)?.timestamp
        }
    }

    private struct EntryContext {
        let guidanceAllowed = WidgetRefreshState.guidanceAllowed
        let pendingMode = SharedWidgetReachabilityState.pending()
        let locationFailed = WidgetRefreshState.hasRecentLocationFailure
    }

    private struct PreparedHomeTimeline: Sendable {
        let entries: [PATCOTrainEntry]
        let reloadAt: Date
        var estimateFetchedAt: Date? = nil
        var guidanceAllowed = false
        var pendingModeID: UUID? = nil
        var lastCompletion: Date? = nil
    }

    private static let preparations = WidgetPreparationQueue<HomeTimelineKey, PreparedHomeTimeline?>()

    func timeline(for configuration: ConfigurationAppIntent, in context: Context) async -> Timeline<PATCOTrainEntry> {
        let start = Date()
        guard await InstalledWidgets.refresh().contains(.home) else {
            return Timeline(entries: emptyTimeline(includeRoute: false).entries, policy: .never)
        }
        let delivery = start.addingTimeInterval(WidgetPreparationPolicy.optionalWorkBudget)
        let workEnd = delivery.addingTimeInterval(-2)
        let health = WidgetRefreshHealth("Home Screen")
        let completed = await RefreshDeadline<PreparedHomeTimeline?>.wait(until: workEnd) {
            let task = await Self.preparations.enqueue(key: HomeTimelineKey()) {
                await WidgetRefreshHealth.$current.withValue(health) {
                    health.recordOperation("Queue", since: start)
                    return await self.prepareTimeline(until: workEnd)
                }
            }
            return await task.value
        }
        let result: PreparedHomeTimeline
        // A shared producer can reach its own cutoff before this caller's timeout.
        if let produced = completed, let prepared = produced {
            result = prepared
        } else {
            // Do not wait for a stuck producer, including one owned by a previous invocation.
            let fallback = await RefreshDeadline<PreparedHomeTimeline>.wait(until: delivery) {
                self.cachedTimeline()
            }
            result = fallback ?? emptyTimeline()
            health.update {
                $0.reloadReason = "Refresh deadline; retry in one minute"
                $0.source = result.entries.first?.departures.isEmpty == false ? "Committed fallback" : "No matching snapshot"
            }
        }
        guard health.collecting else {
            return Timeline(entries: result.entries, policy: .after(result.reloadAt))
        }
        let first = result.entries.first
        let service = Self.projectedWindows(result.entries) { !$0.departures.isEmpty && !$0.isAtStation }
        let gaps = Self.projectedWindows(result.entries) {
            !$0.departures.isEmpty && !$0.isAtStation && $0.catchStatuses.isEmpty
        }
        let expired = Self.projectedWindows(result.entries) { entry in
            guard let expiry = first?.recommendationExpiry, first?.firstComfortableID != nil,
                  first?.isAtStation == false, entry.date >= expiry else { return false }
            return !entry.departures.isEmpty && entry.firstComfortableID == nil
        }
        // Record changes in the prepared indicator, not a claim that iOS redrew it.
        let pendingOrigin = SharedWidgetReachabilityState.pending()?.originId
        var recommendations: [WidgetRefreshHealth.Run.Recommendation] = []
        for entry in result.entries {
            var departure: Date?
            if entry.hasCurrentCatchability(enabled: result.guidanceAllowed, pendingOriginId: pendingOrigin),
               let id = entry.firstComfortableID {
                departure = entry.departures.first { $0.id == id }?.departureDate
            }
            if recommendations.isEmpty || recommendations.last?.departure != departure {
                recommendations.append(.init(from: entry.date, departure: departure))
            }
        }
        health.update {
            $0.recommendations = recommendations
            $0.serviceWindows = result.guidanceAllowed ? service : []
            $0.expiredRecommendations = result.guidanceAllowed ? expired : []
            $0.travelMode = first?.isAtStation == true ? "At station" :
                first?.reachabilityMode.map { $0 == .driving ? "Driving" : "Walking" } ?? "Unknown"
            $0.projectedGaps = result.guidanceAllowed ? gaps : []
            $0.next = result.reloadAt
            $0.estimateTime = result.estimateFetchedAt
            if first?.refreshRequired == true { $0.source = "Refresh required" }
            else if !result.guidanceAllowed { $0.source = "Disabled" }
            else if first?.isAtStation == true { $0.source = "At station" }
            else if first?.departures.isEmpty == false { $0.statuses = first?.catchStatuses.count }
        }
        health.finish()
        return Timeline(entries: result.entries, policy: .after(result.reloadAt))
    }

    private func emptyTimeline(includeRoute: Bool = true) -> PreparedHomeTimeline {
        let now = Date()
        let entry = PATCOTrainEntry(date: now, refreshedAt: now, departures: [], catchStatuses: [:],
            routeTitle: includeRoute ? fallbackRouteTitle : "Departures", specialScheduleTitle: nil, timeZone: patcoCalendar.timeZone,
            originId: nil, scheduleExpired: false, locationTimestamp: nil, locationFreshness: .unavailable,
            locationRequestFailed: false, refreshRequired: true)
        return PreparedHomeTimeline(entries: [entry], reloadAt: now.addingTimeInterval(60))
    }

    private var fallbackRouteTitle: String {
        guard let route = SharedRouteCoordinator.current(), let trip = SharedTripState.current(),
              trip.routeRevision == route.revision else { return "Departures" }
        return routeTitle(origin: trip.origin, destination: trip.destination)
    }

    private func cachedTimeline() -> PreparedHomeTimeline {
        guard let trip = SharedTripState.current() else { return emptyTimeline() }
        let now = Date()
        let snapshot = SharedSpecialScheduleCache.snapshot()
        let context = EntryContext()
        guard trip.specialScheduleRevision == snapshot.revision, !trip.isScheduleExpired(at: now) else {
            return emptyTimeline()
        }
        let latest = WidgetRefreshState.cachedLocation(allowed: context.guidanceAllowed)
        let shared = trip.forHomeDisplay(at: now)
        let stale = latest.map { $0.timestamp > (shared.guidance?.location.timestamp ?? .distantPast) } ?? false
        let departures = shared.upcoming(at: now)
        let title = routeTitle(origin: shared.origin, destination: shared.destination)
        // Keep the timetable rolling even if iOS defers the retry. Only the first
        // entry may carry guidance, and only until the earliest confidence transition.
        let retry = now.addingTimeInterval(60)
        var dates = [now, retry] + departures.prefix(12).map { $0.departureDate.addingTimeInterval(1) }
        var current: PATCOTrainEntry?
        if context.guidanceAllowed, !stale, WidgetActionProgress.current() == nil,
           let guidance = shared.guidance {
            let entry = makeEntry(at: now, refreshedAt: now, specialSchedules: shared.specialSchedules,
                currentLocation: latest, resolvedRoute: (shared.origin, shared.destination), sharedTrip: shared,
                scheduleSnapshot: snapshot, context: context)
            current = entry
            dates += [guidance.homeWidgetExpiry, guidance.recommendationExpiry]
            for deadline in entry.leaveByDates.values {
                dates += [deadline.addingTimeInterval(-60), deadline.addingTimeInterval(1),
                          deadline.addingTimeInterval(1 - Double(StationAccessAllowance.comfortableMarginMinutes * 60))]
            }
        }
        let end = departures.prefix(12).last?.departureDate.addingTimeInterval(1) ?? retry
        let entries = Set(dates.filter { $0 >= now && $0 <= end }).sorted().map { date -> PATCOTrainEntry in
            if date == now, let current { return current }
            let rows: [WidgetDepartureRow] = date < end
                ? departures.drop(while: { $0.departureDate < date }).prefix(8).map(WidgetDepartureRow.init) : []
            return PATCOTrainEntry(date: date, refreshedAt: now, departures: rows,
                catchStatuses: [:], routeTitle: title, specialScheduleTitle: shared.specialSchedules.first {
                    patcoCalendar.isDate($0.serviceDate, inSameDayAs: rows.first?.serviceDate ?? date)
                }?.title, timeZone: patcoCalendar.timeZone, originId: shared.origin.id,
                scheduleExpired: false, locationTimestamp: nil, locationFreshness: .unavailable,
                locationRequestFailed: false, routeRevision: shared.routeRevision, refreshRequired: rows.isEmpty,
                savedTimetableOnly: true, scheduleStatus: snapshot.widgetStatus(for: rows.first?.serviceDate ?? date, at: date),
                schedulePDFURL: snapshot.unappliedPDFURL(for: rows.first?.serviceDate ?? date),
                guidanceExpired: context.guidanceAllowed)
        }
        guard SharedRouteCoordinator.current()?.revision == trip.routeRevision,
              WidgetRefreshState.guidanceAllowed == context.guidanceAllowed,
              SharedWidgetReachabilityState.pending()?.id == context.pendingMode?.id,
              SharedSpecialScheduleCache.snapshot().verificationRevision == snapshot.verificationRevision else {
            return emptyTimeline()
        }
        return PreparedHomeTimeline(entries: entries, reloadAt: retry, estimateFetchedAt: current?.estimateUpdatedAt,
                                    guidanceAllowed: context.guidanceAllowed)
    }

    private static func projectedWindows(_ entries: [PATCOTrainEntry],
                                         matching: (PATCOTrainEntry) -> Bool) -> [DateInterval] {
        guard let first = entries.first else { return [] }
        let horizon = first.date.addingTimeInterval(WidgetPreparationPolicy.timelineLifetime)
        var gaps: [DateInterval] = []
        var start: Date?
        for entry in entries where entry.date < horizon {
            if matching(entry) {
                if start == nil { start = entry.date }
            } else if let began = start {
                gaps.append(DateInterval(start: began, end: entry.date))
                start = nil
            }
        }
        if let start { gaps.append(DateInterval(start: start, end: horizon)) }
        return gaps
    }

    private func prepareTimeline(until workEnd: Date) async -> PreparedHomeTimeline? {
        let now = Date()
        guard now < workEnd else { return nil }
        let recovery = WidgetTimelineRecovery(kind: "NextPATCOTrainWidget")
        let attempt = recovery.begin()
        defer { recovery.complete(attempt) }
        let diagnosticRunID = SharedWidgetDiagnostics.beginWidgetRun(
            preparation: "Build \(recovery.build); cached recovery \(attempt.useCachedData)")
        let lastCompletion = WidgetRefreshState.actionCompletedAt
        let activeAction = WidgetActionProgress.current()
        let actionTrip = WidgetRefreshState.recentActionTrip
        let allowed = WidgetRefreshState.guidanceAllowed
        let cachedLocation = WidgetRefreshState.cachedLocation(allowed: allowed)
        let pendingRefresh = SharedWidgetReachabilityState.pending()
        let travelRequest = WidgetTimelinePolicy.hasUsableGuidance(location: cachedLocation, at: now)
            ? WidgetActionProgress.pendingTravelRefresh(revision: SharedRouteCoordinator.current()?.revision,
                                                        locationTimestamp: cachedLocation?.timestamp) : nil
        let work = WidgetPreparationPolicy.work(recovering: attempt.useCachedData,
            actionInProgress: activeAction != nil, recent: actionTrip, location: cachedLocation,
            request: travelRequest, pendingMode: pendingRefresh != nil, now: now)

        // A successful tap already has a committed trip. A retry may need Maps
        // but never another GPS request or a competing PDF download.
        // Recovery can skip PDF downloads, but should still renew reachability.
        let deadline = workEnd.addingTimeInterval(-1)
        let scheduleOnly: Bool
        if activeAction == nil, actionTrip == nil, travelRequest == nil, pendingRefresh == nil,
           allowed, !attempt.useCachedData,
           WidgetTimelinePolicy.recentScheduleReload(at: now),
           !SharedCurrentLocationCache.freshLocationRequired, let cachedLocation,
           let trip = await SharedTripState.currentAsync(), let guidance = trip.guidance,
           guidance.location.timestamp == cachedLocation.timestamp, !guidance.movementDetected,
           guidance.positionConfirmed == true || guidance.stationaryConfirmed == true,
           guidance.hasFreshMapsEstimate(at: now), guidance.expirationDate.timeIntervalSince(now) > 60 {
            scheduleOnly = true
        } else { scheduleOnly = false }
        let renew = !scheduleOnly && activeAction == nil && actionTrip == nil && travelRequest == nil
            && allowed
        let health = WidgetRefreshHealth.current
        health?.checkpoint(scheduleOnly ? "Schedule only" : (renew ? "GPS" : "Cached location"))
        let manualCheck = WidgetRefreshState.pendingScheduleCheck()
        async let handoff: Void = submitScheduleCheck(manualCheck: manualCheck, regular: work.checksSchedule)
        health?.update {
            if scheduleOnly { $0.operations?["Travel work"] = "Schedule only; reused stationary guidance" }
            $0.operations?["Schedule check"] = manualCheck != nil ? "Manual handoff" :
                (work.checksSchedule ? "Background if due" : "Cached")
        }
        let gpsStart = Date()
        let requested: CLLocation?
        if renew {
            let fix = await RefreshDeadline<CLLocation?>.wait(until: deadline) {
                await WidgetLocationProvider.currentLocation(
                    timeoutSeconds: 6, diagnosticRunID: diagnosticRunID)
            }
            requested = fix ?? nil
            health?.recordOperation("GPS", since: gpsStart, outcome: fix == nil ? " (deadline)" : "")
        } else {
            requested = nil
        }
        WidgetRefreshHealth.current?.update {
            if renew, $0.gps != "Cached" {
                $0.gps = requested.map { LocationGuidancePolicy.isUsable($0, maxAge: 180)
                    ? "Fresh" : "Insufficient accuracy" } ?? "Unavailable"
            }
            else if cachedLocation != nil { $0.gps = "Cached" }
        }
        let location: CLLocation?
        if renew {
            let fallback = SharedCurrentLocationCache.freshLocationRequired ? nil : WidgetRefreshState.authorizedCachedLocation
            let newest = [requested, fallback].compactMap { $0 }.filter {
                LocationGuidancePolicy.isUsable($0, maxAge: 180)
            }.max { $0.timestamp < $1.timestamp }
            // Only prefer a recent precise fix when the new reading agrees and neither shows motion.
            if !SharedCurrentLocationCache.freshLocationRequired, let cachedLocation, let newest,
               LocationGuidancePolicy.isUsable(cachedLocation, maxAge: 30),
               cachedLocation.horizontalAccuracy <= 25, newest.horizontalAccuracy > 50,
               cachedLocation.speed <= 0.5, newest.speed <= 0.5,
               cachedLocation.distance(from: newest) <= 25 {
                location = cachedLocation
                WidgetRefreshHealth.current?.update { $0.gps = "Cached" }
            } else {
                location = newest
            }
            if let location, location.timestamp != requested?.timestamp {
                WidgetRefreshHealth.current?.update { $0.gps = "Cached fallback" }
            }
            SharedWidgetDiagnostics.record("Home Screen location renewal",
                detail: "Run \(diagnosticRunID); location: \(location == nil ? "unavailable" : (requested?.timestamp == location?.timestamp ? "requested" : "cached fallback"))")
        } else {
            location = cachedLocation
        }
        await handoff
        let store = PATCOScheduleStore()
        var refreshedEstimate = false
        if !scheduleOnly, renew || work != .local, lastCompletion == WidgetRefreshState.actionCompletedAt,
           WidgetActionProgress.current() == nil {
            health?.checkpoint("Travel estimate")
            let mapsStart = Date()
            // Isolate the working store: a late Maps completion must not mutate the timeline.
            let refreshed = await RefreshDeadline<Bool>.wait(until: deadline) {
                guard WidgetReachabilitySettings.isEnabled, let location,
                      LocationGuidancePolicy.isUsable(location, maxAge: 180) else { return false }
                let travelStore = PATCOScheduleStore()
                travelStore.applySpecialSchedules(actionTrip?.specialSchedules ?? SharedSpecialScheduleCache.schedules(
                    matching: SpecialScheduleSnapshot.window(now), calendar: patcoCalendar))
                return await self.refreshTravelTimeEstimate(at: Date(), store: travelStore, currentLocation: location,
                    force: renew || pendingRefresh != nil || travelRequest != nil, reloadWidgets: work == .regular,
                    automatic: pendingRefresh == nil && travelRequest == nil, deadline: deadline)
            }
            refreshedEstimate = refreshed ?? false
            health?.recordOperation("Travel estimate", since: mapsStart, outcome: refreshed == nil ? " (deadline; using cache)" : "")
            if work == .repair || pendingRefresh != nil {
                let schedules = SharedSpecialScheduleCache.snapshot().schedules(for: SpecialScheduleSnapshot.window(now))
                store.applySpecialSchedules(schedules)
                let shared = updateSharedTrip(store: store, location: location, specialSchedules: schedules, reloadWidgets: false)
                if let pendingRefresh, let shared, let guidance = shared.guidance {
                    SharedWidgetReachabilityState.completeIfReady(pendingRefresh, originId: shared.origin.id,
                        mode: guidance.mode, hasFreshEstimate: refreshedEstimate && guidance.hasFreshMapsEstimate(at: Date()),
                        isAtStation: LocationGuidancePolicy.isAtStation(guidance.location.location, station: shared.origin.location))
                }
            }
        } else {
            SharedWidgetDiagnostics.record("Widget cached preparation",
                detail: "Run \(diagnosticRunID); reading committed departures without waiting for GPS, Maps or schedules")
        }
        func deliver(_ result: PreparedHomeTimeline) -> PreparedHomeTimeline {
            guard Date() < workEnd else { return result }
            guard let request = travelRequest, let entry = result.entries.first else { return result }
            let currentEstimate = result.estimateFetchedAt.map { $0 >= request.startedAt } ?? false
            let ready = !entry.savedTimetableOnly && !Task.isCancelled
                && request.matches(revision: entry.routeRevision, locationTimestamp: entry.locationTimestamp)
                && (entry.isAtStation || (currentEstimate && !entry.catchStatuses.isEmpty))
            let completed = ready && WidgetActionProgress.completeTravelRefresh(request)
            SharedWidgetDiagnostics.record("Home Screen manual refresh",
                detail: "Request \(request.id); run \(diagnosticRunID); matching guidance prepared: \(ready); acknowledged: \(completed); on-screen redraw not confirmed")
            return result
        }
        func superseded(_ timeline: PreparedHomeTimeline) -> Bool {
            let snapshot = SharedSpecialScheduleCache.snapshot()
            return timeline.entries.first?.routeRevision != SharedRouteCoordinator.current()?.revision
                || !WidgetActionProgress.isCurrentPresentation(ticketID: timeline.entries.first?.workingActionID,
                    kind: timeline.entries.first?.workingAction)
                || timeline.entries.first?.specialScheduleRevision != snapshot.revision
                || timeline.entries.first?.verificationRevision != snapshot.verificationRevision
                || timeline.guidanceAllowed != WidgetRefreshState.guidanceAllowed
                || timeline.pendingModeID != SharedWidgetReachabilityState.pending()?.id
                || timeline.lastCompletion != WidgetRefreshState.actionCompletedAt
        }
        let preparedEstimate = actionTrip?.guidance.flatMap { guidance in
            guidance.hasFreshMapsEstimate(at: now) ? guidance.estimateFetchedAt : nil
        }
        let retryDate = travelRequest.flatMap { request in
            request.mapsRetryDate(now: Date(), refreshed: refreshedEstimate
                || preparedEstimate.map { $0 >= request.startedAt } == true)
        }
        guard Date() < workEnd else { return nil }
        WidgetRefreshHealth.current?.checkpoint("Preparing entries")
        let entryStart = Date()
        defer { health?.recordOperation("Entries", since: entryStart) }
        var timeline = makeHomeTimeline(store: store, location: location, startedAt: now, mapsRetryDate: retryDate,
                                        diagnosticRunID: diagnosticRunID, recoveryRefresh: work != .regular)
        for _ in 0..<2 {
            guard Date() < workEnd else { return nil }
            guard superseded(timeline) else { return deliver(timeline) }
            SharedWidgetDiagnostics.record("Home Screen timeline superseded",
                detail: "Rebuilding for the latest committed route before completion")
            timeline = makeHomeTimeline(store: store, location: WidgetRefreshState.authorizedCachedLocation, startedAt: now,
                                        mapsRetryDate: retryDate, diagnosticRunID: diagnosticRunID, recoveryRefresh: true)
        }
        guard superseded(timeline) else { return deliver(timeline) }
        WidgetRefreshHealth.recordActivity(.widget, reason: "Timeline superseded")
        InstalledWidgets.reload(.home)
        let route = SharedRouteCoordinator.current()
        let neutral = PATCOTrainEntry(date: Date(), refreshedAt: Date(), departures: [], catchStatuses: [:],
            routeTitle: routeTitle(origin: route.flatMap { store.station(for: $0.originId) },
                                   destination: route.flatMap { store.station(for: $0.destinationId) }),
            specialScheduleTitle: nil, timeZone: patcoCalendar.timeZone, originId: route?.originId,
            reachabilityMode: nil, scheduleExpired: false, locationTimestamp: nil,
            locationFreshness: .unavailable, locationRequestFailed: false,
            routeRevision: route?.revision, routeUpdating: true)
        return PreparedHomeTimeline(entries: [neutral], reloadAt: Date().addingTimeInterval(60))
    }

    private func submitScheduleCheck(manualCheck: UUID?, regular: Bool) async {
        guard manualCheck != nil || regular else { return }
        await WidgetScheduleTransfers.shared.submit(manual: manualCheck)
    }

    private func makeHomeTimeline(store: PATCOScheduleStore, location: CLLocation?,
                                  startedAt: Date, mapsRetryDate: Date?,
                                  diagnosticRunID: UUID, recoveryRefresh: Bool = false) -> PreparedHomeTimeline {
        let now = Date()
        // A whole tap can begin and end while entries are being prepared.
        // The route and active ticket alone would look unchanged.
        let lastCompletion = WidgetRefreshState.actionCompletedAt
        let progress = WidgetActionProgress.current(now: now)
        let scheduleSnapshot = SharedSpecialScheduleCache.snapshot()
        let scheduleRevision = scheduleSnapshot.revision
        let verificationRevision = scheduleSnapshot.verificationRevision
        let currentSpecials = scheduleSnapshot.schedules(for: SpecialScheduleSnapshot.window(now))
        WidgetRefreshHealth.current?.update {
            var operations = $0.operations ?? [:]
            operations["Timeline schedule"] = currentSpecials.isEmpty ? "Base timetable" : "Cached special schedules: \(currentSpecials.count)"
            $0.operations = operations
        }
        store.applySpecialSchedules(currentSpecials)
        let startingRevision = SharedRouteCoordinator.current()?.revision
        let recent = WidgetRefreshState.recentActionTrip
        let interactive = recent.flatMap {
            $0.routeRevision == startingRevision && $0.specialScheduleRevision == scheduleRevision ? $0 : nil
        }
        // Capture the revision of the data, never infer it from matching station names afterward.
        var route: (origin: Station?, destination: Station?) = interactive.map { ($0.origin, $0.destination) }
            ?? selectedRoute(in: store, currentLocation: location, reloadKind: "NextPATCOLockScreenWidget")
        let context = EntryContext()
        let candidate = interactive
            ?? updateSharedTrip(store: store, location: location, specialSchedules: currentSpecials,
                                locationAllowed: context.guidanceAllowed, reloadWidgets: false)
        let shared = candidate?.specialScheduleRevision == scheduleRevision ? candidate?.forHomeDisplay(at: now) : nil
        if WidgetRefreshHealth.current?.collecting == true, let candidate, let guidance = candidate.guidance, context.guidanceAllowed,
           guidance.estimateSource == "Driving estimate unavailable" {
            var status = "Valid cache present"
            if shared?.guidance?.estimateSource == "Maps estimate" {
                status = "Retained previous guidance"
            } else {
                _ = SharedTravelTimeEstimateCache.estimate(mode: .driving, origin: candidate.origin,
                    currentLocation: guidance.location.location, now: now, onMiss: { status = $0 })
            }
            WidgetRefreshHealth.current?.update {
                $0.operations = ($0.operations ?? [:]).merging(["Timeline driving cache": status]) { _, new in new }
            }
        }
        if let shared { route = (shared.origin, shared.destination) }
        let preparedRevision = shared?.routeRevision ?? startingRevision
        if shared == nil, route.origin == nil || route.destination == nil || route.origin?.id == route.destination?.id {
            if let saved = WidgetRouteRecovery.savedStations(in: store) {
                route = (saved.origin, saved.destination)
            } else {
                route = (nil, nil)
            }
        }
        // Future entries keep departure times moving if iOS delays a requested
        // timeline reload. They do not wake the extension on their own.
        let departures = shared?.upcoming(at: now) ?? route.origin.flatMap { origin in
            route.destination.map { store.departures(from: origin, to: $0, after: now, limit: 500) }
        } ?? []
        let guidanceExpiration = shared?.guidance?.homeWidgetExpiry
        let feedback = WidgetRefreshState.scheduleFeedback
        let manualFix = WidgetRefreshState.manualFix
        let savedMode = route.origin.flatMap { SharedReachabilityModeStore.savedMode(originId: $0.id, at: now) }
        var expirations = [progress?.expiresAt, guidanceExpiration, feedback?.expiresAt].compactMap { $0 }
            + [manualFix?.addingTimeInterval(120)].compactMap { $0 }
            + scheduleSnapshot.verificationExpirations(after: now)
        if context.guidanceAllowed, let origin = shared?.origin ?? route.origin,
           let fix = shared?.guidance?.location.location ?? location,
           LocationGuidancePolicy.isAtStation(fix, station: origin.location, now: fix.timestamp) {
            expirations.append(fix.timestamp.addingTimeInterval(LocationThresholds.Guidance.stationSelectionAge + 1))
            expirations.append(fix.timestamp.addingTimeInterval(180))
        }
        if let guidance = shared?.guidance, let mode = guidance.mode, let first = departures.first {
            let cutoff = min(guidance.homeWidgetExpiry, guidance.recommendationExpiry)
            if cutoff > now { expirations.append(cutoff) }
            // Switch recommendations at the deadline even between minute entries.
            let buffer = SharedRouteStationTime.minutes(for: first, driving: mode == .driving)
            let lead = Double(guidance.travelMinutes + buffer) * 60
            for departure in departures {
                let deadline = departure.departureDate.addingTimeInterval(-lead)
                if deadline >= cutoff { break }
                if deadline >= now {
                    let margin = Double(StationAccessAllowance.comfortableMarginMinutes * 60)
                    expirations.append(deadline.addingTimeInterval(1 - margin))
                    expirations.append(deadline.addingTimeInterval(-60))
                    expirations.append(deadline.addingTimeInterval(1))
                }
            }
        }
        let showIndicator = UserDefaults(suiteName: WidgetReachabilitySettings.suiteName)?
            .bool(forKey: WidgetRefreshHealth.indicatorKey) == true
        let indicatorEnd = min(guidanceExpiration ?? .distantFuture, now.addingTimeInterval(180))
        let entryDates = WidgetTimelinePolicy.interactiveEntryDates(now: now,
            departures: departures.map(\.departureDate), expirations: expirations + (showIndicator ? [indicatorEnd] : []))
        let unconfirmedDays = WidgetTimelinePolicy.unconfirmedTimesByDay(
            schedules: shared?.specialSchedules ?? currentSpecials, dates: entryDates)
        SharedWidgetDiagnostics.record("Home Screen entry preparation started",
            detail: "Run \(diagnosticRunID); \(entryDates.count) entries; \(departures.count) departures; \(interactive != nil ? "interactive timeline" : "full timeline"); captured schedule snapshot")
        // Advance through the ordered timetable once. Without guidance only the first
        // ten rows can appear, even on the largest widget.
        let available = shared == nil ? departures.filter { !$0.isRemovedBySpecialSchedule } : departures
        var cursor = available.startIndex
        var previous: PATCOTrainEntry?
        var entries = entryDates.compactMap { entryDate -> PATCOTrainEntry? in
            if WidgetPreparationPolicy.requiresRefresh(preparedAt: now, entryDate: entryDate) {
                return PATCOTrainEntry(date: entryDate, refreshedAt: now, departures: [], catchStatuses: [:],
                    routeTitle: routeTitle(origin: route.origin, destination: route.destination),
                    specialScheduleTitle: nil, timeZone: patcoCalendar.timeZone, originId: route.origin?.id,
                    reachabilityMode: nil, scheduleExpired: false, locationTimestamp: nil,
                    locationFreshness: .unavailable, locationRequestFailed: false,
                    routeRevision: preparedRevision, refreshRequired: true)
            }
            while cursor < available.endIndex && available[cursor].departureDate < entryDate { cursor += 1 }
            let scheduleOnly = !context.guidanceAllowed || shared?.guidance?.allowsHomeGuidance(at: entryDate) != true
            let window = available[cursor...].prefix(scheduleOnly ? 10 : 500)
            var entry = makeEntry(
                at: entryDate,
                refreshedAt: now,
                specialSchedules: currentSpecials,
                currentLocation: shared == nil ? nil : location,
                loadedStore: store,
                preparedDepartures: Array(window),
                resolvedRoute: route,
                sharedTrip: shared,
                unconfirmedTimes: unconfirmedDays[patcoCalendar.startOfDay(for: entryDate)] ?? false,
                scheduleSnapshot: scheduleSnapshot,
                context: context
            )
            // An empty or truncated list alone cannot establish the end of service.
            if shared != nil, !entry.scheduleExpired, !entry.scheduleUnverified, !entry.hasUnconfirmedTimes,
               let next = entry.departures.first, !patcoCalendar.isDate(next.departureDate, inSameDayAs: entryDate),
               window.first?.id == next.id,
               scheduleSnapshot.unappliedPDFURL(for: entryDate) == nil {
                entry.serviceEndedToday = true
            }
            if let manualFix, let timestamp = entry.locationTimestamp,
               timestamp.timeIntervalSince(manualFix) >= -0.001, entryDate < manualFix.addingTimeInterval(120) {
                entry.manualLocationTime = manualFix
            }
            if let feedback, entryDate < feedback.expiresAt {
                entry.scheduleRefreshSucceeded = feedback.succeeded
            }
            if shared == nil {
                entry.savedTimetableOnly = true
            } else if entry.reachabilityMode == nil { entry.reachabilityMode = savedMode }
            entry.routeRevision = preparedRevision
            entry.specialScheduleRevision = shared?.specialScheduleRevision ?? scheduleRevision
            entry.verificationRevision = verificationRevision
            entry.workingAction = progress.flatMap { $0.isActive(at: entryDate) ? $0.kind : nil }
            entry.workingActionID = progress.flatMap { $0.isActive(at: entryDate) ? $0.id : nil }
            // Keep guidance deadlines, indicator expiry and local day boundaries.
            if scheduleOnly, entry.catchStatuses.isEmpty, var last = previous,
               (!showIndicator || last.date >= indicatorEnd),
               patcoCalendar.isDate(last.date, inSameDayAs: entryDate) {
                last.date = entryDate
                if last == entry { return nil }
            }
            previous = entry
            return entry
        }
        let serviceDay = entries.first?.departures.first?.serviceDate ?? now
        WidgetRefreshHealth.current?.update {
            let verified = scheduleSnapshot.days[SpecialScheduleSnapshot.key(serviceDay)]?.lastSuccessAt
            $0.operations?["Schedule verification"] = scheduleSnapshot.verificationState(for: serviceDay, at: now)
            $0.operations?["Timeline last verified"] = verified?.ISO8601Format() ?? "Never"
        }
        // Report the first entry's outcome, not a later change in catchability.
        if showIndicator, context.guidanceAllowed, progress == nil, let first = entries.first,
           !first.isAtStation, !first.departures.isEmpty {
            let since = interactive != nil ? (manualFix ?? startedAt) : startedAt
            let fresh = shared?.guidance?.estimateFetchedAt.map { $0 >= since } == true
            let outcome: PATCOTrainEntry.RefreshOutcome = first.catchStatuses.isEmpty
                ? .unavailable : (fresh ? .fresh : .cached)
            for index in entries.indices where entries[index].date < indicatorEnd {
                entries[index].refreshOutcome = entries[index].catchStatuses.isEmpty && outcome != .unavailable ? nil : outcome
            }
        }
        SharedWidgetDiagnostics.record("Home Screen entries prepared",
            detail: "Run \(diagnosticRunID); \(entries.count) entries in \(Date().timeIntervalSince(now)) sec")
        let hasUpcomingService = entries.contains { !$0.departures.isEmpty }
        let moving = shared?.guidance?.approachingOrigin == true
        let stationRecheck: Bool
        if context.guidanceAllowed, hasUpcomingService, let revision = preparedRevision,
           let origin = route.origin, let fix = shared?.guidance?.location.location ?? location,
           let defaults = UserDefaults(suiteName: WidgetReachabilitySettings.suiteName) {
            stationRecheck = WidgetTimelinePolicy.stationRecheck(revision: revision,
                confirmed: entries.first?.isAtStation == true,
                left: LocationGuidancePolicy.hasLeftStation(fix, station: origin.location, now: now),
                now: now, defaults: defaults)
        } else { stationRecheck = false }
        let atStation = entries.first?.isAtStation == true
        let stationary = shared?.guidance.map { !$0.movementDetected &&
            ($0.stationaryConfirmed == true || $0.positionConfirmed == true) } ?? false
        if context.guidanceAllowed, moving || atStation, let stamp = shared?.guidance?.location.timestamp,
           (0...180).contains(now.timeIntervalSince(stamp)) {
            WidgetCommutePattern.record(at: stamp)
            if moving { WidgetPowerPolicy.approached(at: stamp) }
        }
        let power = WidgetPowerPolicy.current(at: now)
        let commute = context.guidanceAllowed && !power.conserve && WidgetCommutePattern.expected(at: now)
        let leaveBy = entries.first.flatMap { entry in
            entry.firstComfortableID.flatMap { entry.leaveByDates[$0] }
        }
        let refresh = WidgetTimelinePolicy.nextRefresh(
            now: Date(), hasService: hasUpcomingService,
            hasGuidance: entries.first?.catchStatuses.isEmpty == false,
            locationTimestamp: shared?.guidance?.location.timestamp ?? location?.timestamp,
            estimateTimestamp: shared?.guidance?.estimateFetchedAt,
            reachabilityEnabled: context.guidanceAllowed,
            moving: moving,
            leaveBy: leaveBy, confirmStation: stationRecheck, atStation: atStation,
            departure: departures.first?.departureDate, commute: commute, stationary: stationary
        )
        let firstEntry = entries.first
        let usable = firstEntry?.catchStatuses.isEmpty == false
        // Routine updates are opportunistic. Only actual approach, station and
        // interactive work can shorten the travel refresh interval.
        let scheduleCheck = max(scheduleSnapshot.nextCheck(after: now),
                                now.addingTimeInterval(SpecialScheduleRefreshPolicy.todayAppInterval))
        let imminent = leaveBy.map { (0...900).contains($0.timeIntervalSince(now)) } ?? false
        let routine = power.routineInterval(approaching: moving, atStation: atStation, imminent: imminent)
        var nextRefresh = refresh.date
        var reason = refresh.reason
        if !moving && !atStation && !stationRecheck {
            let floor = now.addingTimeInterval(max(900, routine ?? 0))
            if nextRefresh < floor {
                nextRefresh = floor
                reason = "Routine background refresh"
            }
        }
        if scheduleCheck < nextRefresh {
            nextRefresh = scheduleCheck
            reason = "Special schedule check"
        }
        if context.guidanceAllowed && hasUpcomingService && !atStation && !usable {
            if let retry = mapsRetryDate, retry > now && retry < nextRefresh {
                nextRefresh = retry
                reason = "Retry manual travel estimate"
            } else if recoveryRefresh || interactive != nil {
                nextRefresh = min(nextRefresh, now.addingTimeInterval(60))
                reason = "Recovery without guidance"
            }
        }
        if DiagnosticCollection.widget.enabled {
            let pending = context.pendingMode
            let blocked = pending?.originId == route.origin?.id && pending != nil
            let locationAge = firstEntry?.locationTimestamp.map { "\(Int(now.timeIntervalSince($0))) sec" } ?? "none"
            let estimateAge = shared?.guidance?.estimateFetchedAt.map { "\(Int(now.timeIntervalSince($0))) sec" } ?? "none"
            SharedWidgetDiagnostics.record("Home Screen reachability prepared",
                detail: "Run \(diagnosticRunID); revision \(preparedRevision.map(String.init) ?? "none"); \(firstEntry?.catchStatuses.count ?? 0) departure statuses; location age \(locationAge); source \(shared?.guidance?.estimateSource ?? "none"); Maps estimate age \(estimateAge); pending mode refresh \(blocked); guidance allowed \(context.guidanceAllowed); next request \(Int(nextRefresh.timeIntervalSince(now))) sec; on-screen redraw not confirmed")
        }
        let estimateSource = context.guidanceAllowed
            ? shared?.guidance?.estimateSource ?? "No usable location guidance" : "Travel guidance disabled"
        WidgetRefreshHealth.current?.update {
            $0.source = estimateSource
            let guidance = context.guidanceAllowed ? shared?.guidance : nil
            $0.motionState = atStation ? "At station" : moving ? "Approaching" :
                guidance?.movementDetected == true ? "Moving" : stationary ? "Stationary" : "Unconfirmed"
            $0.operations?["Commute window"] = commute ? "Learned" : "Regular"
            $0.operations?["Power policy"] = power.tracking ? "Active trip" :
                power.usage.rawValue + (power.lowPower ? "; Low Power Mode" : "")
            $0.speed = guidance?.location.speed
            $0.accuracy = guidance?.location.horizontalAccuracy
            $0.reloadReason = reason
            $0.stationaryReason = guidance?.stationaryReason
            $0.displayExpiry = guidance.flatMap { $0.travelMinutes > 0 ? $0.homeWidgetExpiry : nil }
        }
        if DiagnosticCollection.snapshots.enabled {
            SharedDiagnosticState.record(.homeScreen, origin: route.origin, destination: route.destination,
                                         revision: preparedRevision, nextRequestedAt: nextRefresh,
                                         location: location, travelEstimateSource: estimateSource,
                                         appliedSpecialSchedules: currentSpecials.map { "\($0.title) (\($0.serviceDate.formatted(date: .abbreviated, time: .omitted)))" })
        }
        SharedWidgetDiagnostics.finishWidgetRun(
            diagnosticRunID,
            departureCount: entries.first?.departures.count,
            nextReloadAt: nextRefresh,
            nextReloadReason: reason
        )
        return PreparedHomeTimeline(entries: entries, reloadAt: nextRefresh,
            estimateFetchedAt: shared?.guidance?.estimateFetchedAt, guidanceAllowed: context.guidanceAllowed,
            pendingModeID: context.pendingMode?.id, lastCompletion: lastCompletion)
    }

    @discardableResult
    func refreshTravelTimeEstimate(
        at date: Date,
        store: PATCOScheduleStore,
        currentLocation: CLLocation?,
        force: Bool = false,
        reloadWidgets: Bool = true,
        automatic: Bool = false,
        deadline: Date? = nil,
        ticket: WidgetActionProgress.Ticket? = nil
    ) async -> Bool {
        guard WidgetReachabilitySettings.isEnabled, let currentLocation,
              LocationGuidancePolicy.isUsable(currentLocation, maxAge: 180) else { return false }

        let route = selectedRoute(in: store, currentLocation: currentLocation,
                                  reloadKind: "NextPATCOLockScreenWidget", reloadWidgets: reloadWidgets)
        guard let origin = route.origin,
              let destination = route.destination,
              let firstDeparture = store.departures(
                from: origin,
                to: destination,
                after: date,
                limit: 1
              ).first,
              let mode = WidgetCatchStatus.reachabilityMode(
                for: firstDeparture,
                currentLocation: currentLocation,
                now: date
              ) else {
            return false
        }

        // Resolve the automatic mode using a walking route before requesting
        // the chosen mode's ETA. A cached walking route avoids another request.
        var resolvedMode = mode
        if SharedReachabilityModeStore.needsWalkingProbe(origin: origin, location: currentLocation) {
            guard canStartMaps(deadline: deadline) else { return false }
            let walkingRefreshed = await WidgetTravelTimeEstimator.refresh(
                mode: .walking, origin: origin, currentLocation: currentLocation, force: force, automatic: automatic, deadline: deadline, ticket: ticket)
            if let ticket, WidgetActionProgress.current()?.id != ticket.id { return false }
            resolvedMode = WidgetCatchStatus.reachabilityMode(for: firstDeparture, currentLocation: currentLocation, now: date) ?? mode
            if resolvedMode == .walking { return walkingRefreshed }
        }
        guard canStartMaps(deadline: deadline) else { return false }
        return await WidgetTravelTimeEstimator.refresh(
            mode: resolvedMode,
            origin: origin,
            currentLocation: currentLocation,
            force: force, automatic: automatic, deadline: deadline, ticket: ticket
        )
    }

    private func canStartMaps(deadline: Date?) -> Bool {
        guard WidgetPreparationPolicy.canStartMaps(deadline: deadline) else {
            WidgetRefreshHealth.current?.update {
                $0.operations = ($0.operations ?? [:]).merging(["Maps skipped": "Insufficient refresh budget"]) { _, new in new }
            }
            SharedWidgetDiagnostics.record("Widget optional work skipped",
                detail: "Preparation budget exhausted; using scheduled departures and existing valid guidance")
            return false
        }
        return true
    }

    private static let serviceCalendar = PATCOClock.calendar
    private var patcoCalendar: Calendar { Self.serviceCalendar }

    private func makeEntry(
        at date: Date,
        refreshedAt: Date,
        specialSchedules: [PATCOSpecialSchedule],
        currentLocation: CLLocation?,
        loadedStore: PATCOScheduleStore? = nil,
        preparedDepartures: [Departure]? = nil,
        resolvedRoute: (origin: Station?, destination: Station?)? = nil,
        sharedTrip: SharedTripState.Snapshot? = nil,
        unconfirmedTimes: Bool? = nil,
        scheduleSnapshot: SpecialScheduleSnapshot? = nil,
        context: EntryContext = EntryContext()
    ) -> PATCOTrainEntry {
        let store = loadedStore ?? PATCOScheduleStore()
        if loadedStore == nil && !specialSchedules.isEmpty {
            store.applySpecialSchedules(specialSchedules)
        }

        let calendar = patcoCalendar
        var route = resolvedRoute ?? selectedRoute(in: store, currentLocation: currentLocation)
        let shared = sharedTrip ?? (loadedStore == nil ? updateSharedTrip(store: store, location: currentLocation) : nil)
        if let shared { route = (shared.origin, shared.destination) }
        // An expired reading may still explain the refresh prompt; it never supplies catchability.
        let effectiveLocation = context.guidanceAllowed
            ? (shared?.guidance?.location.location ?? currentLocation) : nil
        let usableLocation = effectiveLocation.flatMap { location in
            date.timeIntervalSince(location.timestamp) <= 15 * 60 ? location : nil
        }
        let locationFreshness = Self.locationFreshness(for: usableLocation, at: date)
        let current = shared?.guidance?.allowsHomeGuidance(at: date) == true
        let departures = preparedDepartures
            ?? shared?.upcoming(at: date) ?? route.origin.flatMap { origin in
            route.destination.map { destination in
                store.departures(from: origin, to: destination, after: date, limit: 500)
            }
        } ?? []
        let pendingRefresh = context.pendingMode.flatMap {
            $0.originId == route.origin?.id ? $0 : nil
        }
        let reachabilityMode = !context.guidanceAllowed ? nil : pendingRefresh.map { WidgetCatchStatus.TravelMode($0.mode) }
            ?? shared?.guidance?.mode.map(WidgetCatchStatus.TravelMode.init) ?? (locationFreshness == .fresh
            ? WidgetCatchStatus.reachabilityMode(
                for: departures.first,
                currentLocation: usableLocation,
                now: date
            )
            : nil)
        var catchStatuses: [UUID: WidgetCatchStatus] = [:]
        var leaveByDates: [UUID: Date] = [:]
        let snapshot = scheduleSnapshot ?? SharedSpecialScheduleCache.snapshot()
        let uncertainTimes = unconfirmedTimes ?? (shared?.specialSchedules ?? specialSchedules).contains {
            $0.hasUnconfirmedTimes(on: date)
        }
        let expiredSchedule = shared?.isScheduleExpired(at: date) ?? (store.feed?.isExpired(on: date) ?? true)
        if context.guidanceAllowed, pendingRefresh == nil, let shared, current, locationFreshness == .fresh,
           !expiredSchedule, !uncertainTimes, snapshot.unappliedPDFURL(for: departures.first?.serviceDate ?? date) == nil {
            let decision = shared.decision(schedule: snapshot)
            let horizon = date.addingTimeInterval(3600)
            var firstComfortableIndex: Int?
            // Include the following option even when the first comfortable train is over an hour away.
            for (index, departure) in departures.enumerated() {
                if index >= 3, departure.departureDate > horizon, let firstComfortableIndex,
                   index > firstComfortableIndex + 1 { break }
                guard snapshot.unappliedPDFURL(for: departure.serviceDate) == nil,
                      let result = decision.catchResult(for: departure, at: date) else { continue }
                let status = WidgetCatchStatus(result)
                leaveByDates[departure.id] = result.leaveBy
                catchStatuses[departure.id] = status
                if status == .reachable && firstComfortableIndex == nil { firstComfortableIndex = index }
            }
        }

        let recommendationExpiry = shared?.guidance.map { min($0.homeWidgetExpiry, $0.recommendationExpiry) }
        let retainedDepartures: [Departure]
        if catchStatuses.isEmpty {
            retainedDepartures = departures.count <= 10 ? departures : Array(departures.prefix(10))
        } else {
            let anchor = WidgetDepartureSelection.displayAnchor(departures, statuses: catchStatuses,
                                                               comfortable: .reachable, tight: .tight)
            retainedDepartures = WidgetDepartureSelection.timelinePayload(departures, isRecommended: { $0.id == anchor })
            let ids = Set(retainedDepartures.map(\.id))
            catchStatuses = catchStatuses.filter { ids.contains($0.key) }
            leaveByDates = leaveByDates.filter { ids.contains($0.key) }
        }
        let serviceDate = retainedDepartures.first?.serviceDate ?? date
        return PATCOTrainEntry(
            date: date,
            refreshedAt: refreshedAt,
            departures: retainedDepartures.map(WidgetDepartureRow.init),
            catchStatuses: catchStatuses,
            routeTitle: routeTitle(origin: shared?.origin ?? route.origin, destination: shared?.destination ?? route.destination),
            fullRouteTitle: (shared?.origin ?? route.origin).flatMap { origin in
                (shared?.destination ?? route.destination).map { "\(origin.name) to \($0.name)" }
            },
            specialScheduleTitle: (shared?.specialSchedules ?? specialSchedules).first(where: { calendar.isDate($0.serviceDate, inSameDayAs: departures.first?.serviceDate ?? date) })?.title,
            timeZone: calendar.timeZone,
            originId: preparedDepartures == nil || shared != nil ? (shared?.origin.id ?? route.origin?.id) : nil,
            originName: route.origin?.name,
            permissionRequired: !context.guidanceAllowed,
            mapsUnavailable: shared?.guidance?.estimateSource == "Driving estimate unavailable",
            reachabilityMode: reachabilityMode?.sharedMode,
            scheduleExpired: expiredSchedule,
            locationTimestamp: effectiveLocation?.timestamp,
            locationFreshness: locationFreshness,
            locationRequestFailed: context.locationFailed,
            hasUnconfirmedTimes: uncertainTimes,
            isAtStation: usableLocation.flatMap { location in
                route.origin.map { LocationGuidancePolicy.isAtStation(location, station: $0.location, now: date) }
            } ?? false,
            lastAtOrigin: usableLocation.flatMap { fix -> Date? in
                guard let origin = route.origin, (0..<180).contains(date.timeIntervalSince(fix.timestamp)),
                      LocationGuidancePolicy.isAtStation(fix, station: origin.location, now: fix.timestamp)
                else { return nil }
                return fix.timestamp
            },
            stationConfirmationExpired: effectiveLocation.map { fix in
                guard let origin = route.origin, date.timeIntervalSince(fix.timestamp) >= 180 else { return false }
                return LocationGuidancePolicy.isAtStation(fix, station: origin.location, now: fix.timestamp)
            } ?? false,
            leaveByDates: leaveByDates,
            scheduleUnverified: !snapshot.isVerified(for: date, at: date),
            specialScheduleRevision: shared?.specialScheduleRevision,
            scheduleStatus: snapshot.widgetStatus(for: serviceDate, at: date),
            schedulePDFURL: snapshot.unappliedPDFURL(for: serviceDate),
            guidanceExpired: context.guidanceAllowed && !current && shared?.guidance != nil,
            guidanceTimestamp: shared?.guidance?.leaveByTimestamp,
            recommendationExpiry: recommendationExpiry,
            estimateUpdatedAt: shared?.guidance?.estimateFetchedAt ?? shared?.guidance?.location.timestamp
        )
    }

    func updateSharedTrip(store: PATCOScheduleStore, location: CLLocation?, specialSchedules: [PATCOSpecialSchedule]? = nil,
                                      locationAllowed: Bool? = nil,
                                      reloadWidgets: Bool = true) -> SharedTripState.Snapshot? {
        guard let route = SharedRouteCoordinator.current() else { return nil }
        guard let update = SharedTripState.update(store: store, routeRevision: route.revision, location: location,
                         locationAllowed: locationAllowed ?? WidgetRefreshState.guidanceAllowed,
                         specialSchedules: specialSchedules ?? SharedSpecialScheduleCache.schedules(matching: SpecialScheduleSnapshot.window(Date()), calendar: patcoCalendar),
                         reuseLoadedStore: true) else {
            return SharedTripState.current()
        }
        if reloadWidgets && update.shouldReloadWidgets {
            WidgetRefreshHealth.recordActivity(.widget, reason: "Shared trip updated")
            InstalledWidgets.reload()
        }
        return update.snapshot
    }

    private static func locationFreshness(for location: CLLocation?, at date: Date) -> WidgetLocationFreshness {
        guard let location else { return .unavailable }

        let age = date.timeIntervalSince(location.timestamp)
        if WidgetTimelinePolicy.hasUsableGuidance(location: location, at: date) {
            return .fresh
        }
        if (0...15 * 60).contains(age) {
            return .recent
        }
        return .unavailable
    }

    func selectedRoute(in store: PATCOScheduleStore, currentLocation: CLLocation?,
                                   reloadKind: String? = nil, reloadWidgets: Bool = true) -> (origin: Station?, destination: Station?) {
        var previous = SharedRouteCoordinator.current()
        if previous == nil {
            let saved = WidgetRouteRecovery.savedStations(in: store)
            if saved == nil && SharedRouteDefaults.savedRoute() != nil { return (nil, nil) }
            if let origin = saved?.origin ?? station(named: "Lindenwold", in: store),
               let destination = saved?.destination ?? store.locust {
                previous = SharedRouteCoordinator.commit(originId: origin.id, destinationId: destination.id)
            }
        }
        let now = Date()
        var arrivalCheck: DestinationArrivalGate?
        let route = SharedRouteCoordinator.resolveWidgetRoute(location: currentLocation, stations: store.stations, now: now,
            onArrivalCheck: { arrivalCheck = $0 }) ?? previous
        if DiagnosticCollection.widget.enabled, let location = currentLocation, let previous,
           let destination = store.station(for: previous.destinationId) {
            let distance = Int(location.distance(from: destination.location))
            let accuracy = Int(location.horizontalAccuracy)
            let age = Int(now.timeIntervalSince(location.timestamp))
            let decision = arrivalCheck?.diagnosticDescription(for: location, now: now) ?? "Arrival check unavailable"
            SharedWidgetDiagnostics.record("Widget arrival check", detail: "Destination \(destination.name): \(distance) m away; accuracy \(accuracy) m; reading \(age) sec old; \(route?.revision != previous.revision ? "route changed" : "route unchanged"); \(decision). Confirmation requires distinct stopped readings spanning 5 sec with accuracy up to 20 m and drift up to 10 m, or 10 sec with accuracy up to 50 m; speed 0 to 0.5 m/sec, gaps no longer than 15 sec, distance plus accuracy within 150 m, an unambiguous station, and readings newer than the route selection.")
        }
        if let route {
            SharedWidgetDiagnostics.record("Widget shared route", detail: "Revision \(route.revision): \(store.station(for: route.originId)?.name ?? route.originId) to \(store.station(for: route.destinationId)?.name ?? route.destinationId); \(route.reason)")
            if route.revision != previous?.revision {
                if route.endsJourneyTracking {
                    SharedJourneyTracking.end()
                }
                _ = updateSharedTrip(store: store, location: currentLocation, reloadWidgets: false)
                if reloadWidgets {
                    // The caller already builds its own timeline; only invalidate its sibling.
                    if let reloadKind {
                        if reloadKind == "NextPATCOTrainWidget" {
                            WidgetRefreshHealth.recordActivity(.widget, reason: "Route changed")
                        }
                        InstalledWidgets.reload(.matching([reloadKind]))
                    } else {
                        WidgetRefreshHealth.recordActivity(.widget, reason: "Route changed")
                        InstalledWidgets.reload()
                    }
                }
            }
            return (store.station(for: route.originId), store.station(for: route.destinationId))
        }
        return (nil, nil)
    }

    private func routeTitle(origin: Station?, destination: Station?) -> String {
        guard let origin, let destination else {
            return "PATCO"
        }

        return "\(shortName(for: origin)) to \(shortName(for: destination))"
    }

    private func shortName(for station: Station) -> String {
        station.name == "15/16th and Locust" ? "15/16th" : station.name
    }

    private func station(named name: String, in store: PATCOScheduleStore) -> Station? {
        store.stations.first { $0.name == name }
    }
}
