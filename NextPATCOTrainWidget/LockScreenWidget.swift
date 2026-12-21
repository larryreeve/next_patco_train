import ActivityKit
import CoreLocation
import MapKit
import SwiftUI
import WidgetKit
import AppIntents

private struct PATCOLockScreenEntry: TimelineEntry {
    let date: Date
    let departureDates: [Date]
    let originName: String
    let destinationName: String
    var catchStatuses: [Date: WidgetCatchStatus] = [:]
    var routeRevision: Int? = nil
    var refreshCompleted = false
    var hasUnconfirmedTimes = false
    var originId: Station.ID? = nil
    var refreshRequired = false
    var scheduleUnverified = false
    var specialScheduleRevision: String? = nil
    var routeUpdating = false
    var scheduleStatus: String? = nil
}

// WidgetKit's completion is invoked once after the main-actor location request finishes.
private struct LockScreenTimelineCompletion: @unchecked Sendable {
    let call: (Timeline<PATCOLockScreenEntry>) -> Void
}

private struct LockScreenSnapshotCompletion: @unchecked Sendable {
    let call: (PATCOLockScreenEntry) -> Void
}

private struct PATCOLockScreenProvider: TimelineProvider {
    func placeholder(in context: Context) -> PATCOLockScreenEntry {
        let now = Date()
        return PATCOLockScreenEntry(
            date: now,
            departureDates: [15, 30, 45].map { now.addingTimeInterval(TimeInterval($0 * 60)) },
            originName: "Ashland",
            destinationName: "15/16th"
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (PATCOLockScreenEntry) -> Void) {
        let callback = LockScreenSnapshotCompletion(call: completion)
        SharedStorageExecutor.enqueue { buildSnapshot(completion: callback.call) }
    }

    private func buildSnapshot(completion: @escaping (PATCOLockScreenEntry) -> Void) {
        // Previews must not resolve arrivals, publish state, or build future entries.
        let now = Date()
        let route = SharedRouteCoordinator.current()
        let candidate = SharedTripState.current()
        let shared = candidate?.routeRevision == route?.revision ? candidate : nil
        let store = PATCOScheduleStore()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let dates = (-1...1).compactMap { calendar.date(byAdding: .day, value: $0, to: now) }
        let snapshot = SharedSpecialScheduleCache.snapshot()
        let schedules = snapshot.schedules(for: dates, calendar: calendar)
        store.applySpecialSchedules(schedules)
        let origin = route.flatMap { store.station(for: $0.originId) }
        let destination = route.flatMap { store.station(for: $0.destinationId) }
        let departures = shared?.upcoming(at: now) ?? origin.flatMap { origin in
            destination.map { store.departures(from: origin, to: $0, after: now, limit: 3) }
        } ?? []
        let selected = WidgetDepartureSelection.select(departures, limit: 3)
        let allowed = WidgetRefreshState.guidanceAllowed && origin.map {
            !SharedWidgetReachabilityState.blocksCatchability(originId: $0.id)
        } == true
        let decision = shared?.decision(schedule: snapshot)
        let statuses = Dictionary(selected.compactMap { departure -> (Date, WidgetCatchStatus)? in
            guard allowed,
                  let result = decision?.catchResult(for: departure, at: now, enforceOneHourLimit: true) else { return nil }
            return (departure.departureDate, WidgetCatchStatus(result))
        }, uniquingKeysWith: { first, _ in first })
        let unconfirmed = WidgetTimelinePolicy.unconfirmedTimesByDay(schedules: schedules, dates: [now])
        completion(PATCOLockScreenEntry(date: now, departureDates: selected.map(\.departureDate),
            originName: origin?.name ?? "PATCO", destinationName: destination?.name ?? "",
            catchStatuses: statuses, routeRevision: route?.revision,
            hasUnconfirmedTimes: unconfirmed[calendar.startOfDay(for: now)] ?? false, originId: origin?.id,
            scheduleUnverified: !snapshot.isVerified(for: now, at: now),
            specialScheduleRevision: shared?.specialScheduleRevision))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PATCOLockScreenEntry>) -> Void) {
        let callback = LockScreenTimelineCompletion(call: completion)
        Task {
            guard await InstalledWidgets.refresh().contains(.lock) else {
                let empty = PATCOLockScreenEntry(date: Date(), departureDates: [], originName: "PATCO", destinationName: "")
                callback.call(Timeline(entries: [empty], policy: .never))
                return
            }
            let authorized = await MainActor.run {
                let status = CLLocationManager().authorizationStatus
                return status == .authorizedAlways || status == .authorizedWhenInUse
            }
            SharedStorageExecutor.enqueue { buildTimeline(authorized: authorized, completion: callback.call) }
        }
    }

    private func buildTimeline(authorized: Bool, completion: @escaping (Timeline<PATCOLockScreenEntry>) -> Void) {
        let recovery = WidgetTimelineRecovery(kind: "NextPATCOLockScreenWidget")
        let attempt = recovery.begin()
        let finish: (Timeline<PATCOLockScreenEntry>) -> Void = { timeline in
            recovery.complete(attempt)
            completion(timeline)
        }
        SharedWidgetDiagnostics.record("Lock Screen preparation started",
            detail: "Build \(recovery.build); cached recovery \(attempt.useCachedData)")
        if !authorized { SharedCurrentLocationCache.clear() }
        let allowed = authorized && WidgetReachabilitySettings.isEnabled
        let location = allowed ? SharedCurrentLocationCache.location(maxAge: 15 * 60) : nil
        let logging = DiagnosticCollection.widget.enabled
        let request = logging ? SharedWidgetDiagnostics.latestReloadRequest : nil
        let runId = logging ? UUID() : nil
        if let runId {
            let detail = request.map { "Latest request \($0.id); \($0.action); expected revision \($0.revision); \(Int(max(0, Date().timeIntervalSince($0.date)))) sec since request (trigger not exposed by iOS)" }
            SharedWidgetDiagnostics.record("Lock Screen timeline requested", detail: "Run \(runId); \(detail ?? "No recorded widget action reload request")")
        }
        let routeChanged = SharedRouteCoordinator.current().map {
            $0.revision != UserDefaults.standard.object(forKey: "lockScreen.lastPreparedRevision") as? Int
        } ?? false
        if attempt.useCachedData {
            let timeline = makeCurrentTimeline(currentLocation: location, allowed: allowed,
                reloadRequest: request, runId: runId)
            finish(Timeline(entries: timeline.entries, policy: .after(Date().addingTimeInterval(60))))
            return
        }
        if SharedTripState.current() != nil && (routeChanged || WidgetRefreshState.recentActionTrip != nil) {
            SharedWidgetDiagnostics.record("Lock Screen route prioritized",
                detail: "Publishing committed route immediately without waiting for GPS")
            finish(makeCurrentTimeline(currentLocation: location, allowed: allowed,
                reloadRequest: request, runId: runId))
            return
        }
        let callback = LockScreenTimelineCompletion(call: finish)
        Task {
            await WidgetScheduleTransfers.shared.submit()
            SharedStorageExecutor.enqueue {
                callback.call(makeCurrentTimeline(currentLocation: location, allowed: allowed, reloadRequest: request, runId: runId))
            }
        }
    }

    private func makeCurrentTimeline(currentLocation: CLLocation?, allowed: Bool,
                                     reloadRequest: SharedWidgetDiagnostics.ReloadRequest? = nil,
                                     runId: UUID? = nil) -> Timeline<PATCOLockScreenEntry> {
        var timeline = makeTimeline(at: Date(), currentLocation: currentLocation, allowed: allowed,
                                    reloadRequest: reloadRequest, runId: runId)
        // Another widget process may reverse the route while this timeline is being built.
        for _ in 0..<2 {
            guard timeline.entries.first?.routeRevision != SharedRouteCoordinator.current()?.revision
                    || timeline.entries.first?.specialScheduleRevision != SharedSpecialScheduleCache.snapshot().revision else { return timeline }
            SharedWidgetDiagnostics.record("Lock Screen timeline superseded",
                detail: "Rebuilding for the latest committed route before completion")
            timeline = makeTimeline(at: Date(), currentLocation: currentLocation, allowed: allowed,
                                    reloadRequest: reloadRequest, runId: runId)
        }
        if timeline.entries.first?.routeRevision != SharedRouteCoordinator.current()?.revision
            || timeline.entries.first?.specialScheduleRevision != SharedSpecialScheduleCache.snapshot().revision {
            InstalledWidgets.reload(.lock)
            let store = PATCOScheduleStore()
            let route = SharedRouteCoordinator.current()
            let neutral = PATCOLockScreenEntry(date: Date(), departureDates: [],
                originName: route.flatMap { store.station(for: $0.originId)?.name } ?? "PATCO",
                destinationName: route.flatMap { store.station(for: $0.destinationId)?.name } ?? "",
                routeRevision: route?.revision, routeUpdating: true)
            return Timeline(entries: [neutral], policy: .after(Date().addingTimeInterval(60)))
        }
        return timeline
    }

    private func makeTimeline(at now: Date, currentLocation: CLLocation?, allowed: Bool, reloadRequest: SharedWidgetDiagnostics.ReloadRequest? = nil, runId: UUID? = nil) -> Timeline<PATCOLockScreenEntry> {
        let store = PATCOScheduleStore()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let serviceDates = (-1...1).compactMap { calendar.date(byAdding: .day, value: $0, to: now) }
        let scheduleSnapshot = SharedSpecialScheduleCache.snapshot()
        let scheduleRevision = scheduleSnapshot.revision
        let specialSchedules = scheduleSnapshot.schedules(for: serviceDates, calendar: calendar)
        if !specialSchedules.isEmpty {
            store.applySpecialSchedules(specialSchedules)
        }
        let startingRevision = SharedRouteCoordinator.current()?.revision
        var route = NextPATCOTrainWidgetProvider().selectedRoute(in: store, currentLocation: currentLocation,
                                                               reloadKind: "NextPATCOTrainWidget")
        let candidate = WidgetRefreshState.recentActionTrip
            ?? NextPATCOTrainWidgetProvider().updateSharedTrip(store: store, location: currentLocation,
            specialSchedules: specialSchedules, locationAllowed: allowed, reloadWidgets: false)
        let shared = candidate?.specialScheduleRevision == scheduleRevision ? candidate : nil
        if let shared { route = (shared.origin, shared.destination) }
        // Never stamp an old result with a newer revision, even if endpoints match again.
        let routeRevision = shared?.routeRevision ?? startingRevision
        let departures: [Departure]
        if let shared {
            departures = shared.upcoming(at: now)
        } else if let origin = route.origin, let destination = route.destination {
            departures = store.departures(from: origin, to: destination, after: now, limit: 500)
        } else {
            departures = []
        }

        let confirmationEnd = LockScreenRefreshFeedback.visibleUntil(at: now)
        let scheduledDates = WidgetTimelinePolicy.entryDates(now: now, departures: departures.map(\.departureDate),
                                                            guidanceExpiration: shared?.guidance?.expirationDate)
        let entryDates = Array(Set(scheduledDates + (confirmationEnd.map { [$0] } ?? [])
            + scheduleSnapshot.verificationExpirations(after: now))).sorted()
        let unconfirmedDays = WidgetTimelinePolicy.unconfirmedTimesByDay(
            schedules: specialSchedules, dates: entryDates)
        let decision = shared?.decision(schedule: scheduleSnapshot)
        let showGuidance = allowed && decision != nil && route.origin.map {
            !SharedWidgetReachabilityState.blocksCatchability(originId: $0.id)
        } == true
        // Both lists are chronological. Advance once and retain only visible transitions.
        var first = departures.startIndex
        var previous: PATCOLockScreenEntry?
        let entries = entryDates.compactMap { date -> PATCOLockScreenEntry? in
            if previous?.refreshRequired == true { return nil }
            if WidgetPreparationPolicy.requiresRefresh(preparedAt: now, entryDate: date) {
                let expired = PATCOLockScreenEntry(date: date, departureDates: [],
                    originName: route.origin?.name ?? "PATCO", destinationName: route.destination?.name ?? "",
                    routeRevision: routeRevision, originId: route.origin?.id, refreshRequired: true)
                previous = expired
                return expired
            }
            while first < departures.endIndex && departures[first].departureDate < date { first += 1 }
            let selected = departures[first...].prefix(3)
            let unconfirmed = unconfirmedDays[calendar.startOfDay(for: date)] ?? false
            let statuses = Dictionary(selected.compactMap { departure -> (Date, WidgetCatchStatus)? in
                guard showGuidance, !unconfirmed,
                      scheduleSnapshot.unappliedPDFURL(for: departure.serviceDate) == nil,
                      let result = decision?.catchResult(for: departure, at: date, enforceOneHourLimit: true) else { return nil }
                return (departure.departureDate, WidgetCatchStatus(result))
            }, uniquingKeysWith: { first, _ in first })
            let entry = PATCOLockScreenEntry(
                date: date,
                departureDates: selected.map(\.departureDate),
                originName: shared?.origin.name ?? route.origin?.name ?? "PATCO",
                destinationName: shared?.destination.name ?? route.destination?.name ?? "",
                catchStatuses: statuses,
                routeRevision: routeRevision,
                refreshCompleted: confirmationEnd.map { date < $0 } ?? false,
                hasUnconfirmedTimes: unconfirmed,
                originId: shared?.origin.id ?? route.origin?.id,
                scheduleUnverified: !scheduleSnapshot.isVerified(for: date, at: date),
                specialScheduleRevision: shared?.specialScheduleRevision ?? scheduleRevision,
                scheduleStatus: scheduleSnapshot.widgetStatus(for: selected.first?.serviceDate ?? date, at: date)
            )
            if let last = previous, last.departureDates == entry.departureDates,
               last.catchStatuses == entry.catchStatuses, last.scheduleStatus == entry.scheduleStatus,
               last.refreshCompleted == entry.refreshCompleted, last.hasUnconfirmedTimes == entry.hasUnconfirmedTimes,
               last.scheduleUnverified == entry.scheduleUnverified, calendar.isDate(last.date, inSameDayAs: date) {
                return nil
            }
            previous = entry
            return entry
        }
        let journey = SharedRouteCoordinator.current()?.journey
        let legacyActivity = journey == nil && Activity<PATCOTripActivityAttributes>.activities.contains {
            ($0.activityState == .active || $0.activityState == .stale)
                && $0.attributes.originName == route.origin?.name
                && $0.attributes.destinationName == route.destination?.name
                && $0.content.state.departureDate <= now.addingTimeInterval(3600)
                && !ScheduledTripExpiration.hasExpired(arrivalDate: $0.content.state.arrivalDate, now: now)
        }
        let hasActiveTrip = journey.map { $0.isActive(at: now) && $0.departure <= now.addingTimeInterval(3600) }
            ?? legacyActivity
        let nextRefresh = min(scheduleSnapshot.nextCheck(after: now), WidgetTimelinePolicy.lockScreenRefresh(
            now: now, trackingDeadline: journey?.isActive(at: now) == false ? nil : SharedJourneyTracking.deadline,
            hasActiveTrip: hasActiveTrip
        ))
        SharedWidgetDiagnostics.record("Lock Screen timeline prepared", detail: "\(departures.count) departures; next requested \(nextRefresh.formatted(date: .omitted, time: .shortened)); \(Int(nextRefresh.timeIntervalSince(now) / 60))-minute interval")
        let recordedRevision = routeRevision
        if let runId {
            let result = reloadRequest.map {
                "Request \($0.id); \($0.outcome(revision: recordedRevision, originId: route.origin?.id, destinationId: route.destination?.id))"
            } ?? "No recorded widget action reload request"
            SharedWidgetDiagnostics.record("Lock Screen route loaded", detail: "Run \(runId); \(result); loaded revision \(recordedRevision.map(String.init) ?? "unknown"): \(route.origin?.name ?? "none") to \(route.destination?.name ?? "none"); timeline prepared for WidgetKit, on-screen redraw not confirmed")
        }
        UserDefaults.standard.set(recordedRevision, forKey: "lockScreen.lastPreparedRevision")
        if DiagnosticCollection.snapshots.enabled {
            SharedDiagnosticState.record(.lockScreen, origin: route.origin, destination: route.destination,
                                     revision: recordedRevision, nextRequestedAt: nextRefresh,
                                     location: currentLocation, travelEstimateSource: shared?.guidance?.estimateSource ?? "Scheduled times only",
                                     appliedSpecialSchedules: specialSchedules.map { "\($0.title) (\($0.serviceDate.formatted(date: .abbreviated, time: .omitted)))" })
        }
        return Timeline(entries: entries, policy: .after(nextRefresh))
    }
}

private struct PATCOLockScreenView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: PATCOLockScreenEntry

    private let visibleCatchStatuses: [Date: WidgetCatchStatus]

    init(entry: PATCOLockScreenEntry) {
        self.entry = entry
        if WidgetReachabilitySettings.isEnabled, let originId = entry.originId,
           !SharedWidgetReachabilityState.blocksCatchability(originId: originId) {
            visibleCatchStatuses = entry.catchStatuses
        } else {
            visibleCatchStatuses = [:]
        }
    }

    var body: some View {
        VStack(alignment: .center, spacing: 2) {
            Text(entry.destinationName.isEmpty ? "PATCO" : "\(shortName(entry.originName)) → \(shortName(entry.destinationName))")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)

            if let status = entry.scheduleStatus, !entry.departureDates.isEmpty {
                Text(status)
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else if entry.hasUnconfirmedTimes {
                Text("Check overnight times")
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            if !entry.departureDates.isEmpty {
                let times = departureTimesText
                ViewThatFits(in: .horizontal) {
                    times.font(.subheadline.monospacedDigit().bold()).fixedSize()
                    // Keep the weekday and both AM/PM groups when the row crosses midnight.
                    times.font(.caption.monospacedDigit().bold())
                        .allowsTightening(true)
                        .minimumScaleFactor(0.75)
                }
                .lineLimit(1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                        "Scheduled departures: " + entry.departureDates
                            .map { date in
                                PATCOClock.accessibleTimeText(date, now: entry.date)
                                    + (visibleCatchStatuses[date].map { ", \($0.accessibilityDescription)" } ?? "")
                            }
                            .joined(separator: ", ")
                    )

            } else {
                Text(entry.refreshRequired ? "Open app to update times" : entry.routeUpdating ? "Updating route…" : "Open app for train times")
                    .font(.caption)
                    .lineLimit(2)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, alignment: .center)
        .containerBackground(.clear, for: .widget)
        .widgetURL(URL(string: "patconext://widget"))
    }

    private func shortName(_ name: String) -> String {
        name.replacingOccurrences(of: " and Locust", with: "")
            .replacingOccurrences(of: " and ", with: " & ")
    }

    private var departureTimesText: Text {
        let hourFormat = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "h a"
        let twelveHour = hourFormat.contains("a")
        let calendar = PATCOClock.calendar
        let dates = entry.departureDates
        var text = Text("")
        for (index, date) in dates.enumerated() {
            let previous = index == 0 ? entry.date : dates[index - 1]
            let newDay = !calendar.isDate(date, inSameDayAs: previous)
            if index > 0 { text = Text("\(text)\u{2009}·\u{2009}") }
            if newDay {
                let weekday = PATCOClock.formattedTime(date, format: "EEE", timeZone: calendar.timeZone)
                text = Text("\(text)\(Text(weekday).font(.caption2.bold()))\u{2009}")
            }
            let format = twelveHour ? "h:mm" : "HH:mm"
            var time = AttributedString(PATCOClock.formattedTime(date, format: format,
                timeZone: calendar.timeZone) + PATCOClock.timeZoneSuffix(date))
            time.foregroundColor = renderingMode == .fullColor
                ? visibleCatchStatuses[date]?.color ?? .primary
                : .primary
            text = Text("\(text)\(Text(time))")
            // Label each uninterrupted AM/PM group once.
            let next = dates.dropFirst(index + 1).first
            if twelveHour, next.map({
                !calendar.isDate(date, inSameDayAs: $0)
                    || calendar.component(.hour, from: date) / 12 != calendar.component(.hour, from: $0) / 12
            }) ?? true {
                let period = PATCOClock.formattedTime(date, format: "a", timeZone: calendar.timeZone)
                text = Text("\(text)\(Text(period).font(.caption2.bold()))")
            }
        }
        return text
    }
}

struct NextPATCOLockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextPATCOLockScreenWidget", provider: PATCOLockScreenProvider()) { entry in
            PATCOLockScreenView(entry: entry)
        }
        .configurationDisplayName("Next PATCO Train")
        .description("See the next three scheduled trains and open the app from the Lock Screen.")
        .supportedFamilies([.accessoryRectangular])
    }
}
