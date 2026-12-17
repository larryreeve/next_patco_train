import Foundation
import Observation

/// Owns browsing dates and schedule refresh/recovery state, not the active journey.
@MainActor @Observable
final class HomeScheduleController {
    let store: PATCOScheduleStore
    let specialSchedules: PATCOSpecialScheduleProvider
    var selectedScheduleDate = Date()
    var draftScheduleDate = Date()
    var lateNightPreview: Date?
    var isCheckingFutureSpecialSchedule = false
    var futureSpecialScheduleCheckFailed = false
    var isScheduleRecoveryRefreshing = false
    var scheduleRecoveryMessage: String?

    init(store: PATCOScheduleStore = PATCOScheduleStore(),
         specialSchedules: PATCOSpecialScheduleProvider = PATCOSpecialScheduleProvider()) {
        self.store = store
        self.specialSchedules = specialSchedules
    }

    var patcoCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    var isViewingToday: Bool {
        patcoCalendar.isDate(selectedScheduleDate, inSameDayAs: Date())
    }

    var lastSelectableScheduleDate: Date {
        max(patcoCalendar.startOfDay(for: Date()), store.scheduleFeedEndDate ?? Date())
    }

    var isUsingCachedSchedule: Bool {
        specialSchedules.errorMessage != nil && store.activeSpecialSchedule != nil
    }

    func planningDepartures(from origin: Station, to destination: Station, after date: Date,
                            returningFrom outbound: Departure? = nil, includeFollowingDay: Bool = false,
                            limit: Int? = nil) async -> (trains: [Departure], warning: String?) {
        guard let feed = store.baseScheduleFeed, store.loadError == nil, !feed.isExpired() else {
            return ([], "Schedule unavailable. Refresh departures and try again.")
        }
        let calendar = patcoCalendar
        let earliest = max(date, Date(), outbound?.arrivalDate ?? .distantPast)
        let day = calendar.startOfDay(for: includeFollowingDay ? earliest : date)
        let followingDay = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        let lastDay = min(lastSelectableScheduleDate, includeFollowingDay ? followingDay : day)
        guard lastDay >= day,
              let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: lastDay)) else {
            return ([], "No timetable is available for this date.")
        }
        guard earliest < end else { return ([], nil) }
        let check = await SharedSpecialScheduleCache.refreshIfNeeded(from: day, calendar: calendar)
        let planningStore = PATCOScheduleStore(feed: feed)
        planningStore.applySpecialSchedules(check.schedules)
        let scheduled = planningStore.departures(from: origin, to: destination, after: earliest, limit: nil)
        let options = DepartureTimePlanning.options(scheduled, after: max(earliest, Date()), before: end,
                                                    returningFrom: outbound)
        let checkFailed = includeFollowingDay ? check.failed : check.selectedDateFailed
        let warning = checkFailed ? "Special schedules could not be fully verified. Check PATCO before traveling." : nil
        return (limit.map { Array(options.prefix($0)) } ?? options, warning)
    }

    @MainActor
    func forceGTFSUpdate(
        progress: @escaping @MainActor (PATCOGTFSUpdateService.UpdateStage) -> Void,
        onUpdated: (Bool) -> Void, onReload: (String) -> Void
    ) async -> String {
        guard let currentFeed = store.baseScheduleFeed else {
            return "Unable to refresh the schedule because the current schedule could not be loaded."
        }

        let result = await PATCOGTFSUpdateService.shared.updateIfNeeded(
            currentFeed: currentFeed,
            force: true,
            progress: progress
        )
        switch result {
        case .updated:
            progress(.reloading)
            store.load()
            applyCachedSpecialSchedules()
            onUpdated(true)
            onUpdated(false)
            onReload("Schedule updated")
            return "Schedule updated."
        case .current:
            // A successful unchanged check still updates the cached check timestamp.
            store.load()
            applyCachedSpecialSchedules()
            onUpdated(false)
            return "Current schedule is the latest."
        case .notNeeded:
            return "Current schedule is the latest."
        case .failed:
            return "Unable to refresh the schedule. Try again."
        }
    }

    var selectedScheduleDateHeaderText: String {
        let formatter = DateFormatter()
        formatter.calendar = patcoCalendar
        formatter.timeZone = patcoCalendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(isViewingToday ? "MMM d" : "EEE MMM d")
        let date = formatter.string(from: selectedScheduleDate)
        return isViewingToday ? "Today, \(date)" : date
    }

    var sharedSpecialSchedules: [PATCOSpecialSchedule] {
        let dates = (-1...1).compactMap { patcoCalendar.date(byAdding: .day, value: $0, to: Date()) }
        return SharedSpecialScheduleCache.schedules(matching: dates, calendar: patcoCalendar)
    }

    @MainActor
    func refreshScheduleFeed(onUpdated: (Bool) -> Void, onReload: (String) -> Void) async {
        if let currentFeed = store.baseScheduleFeed {
            let updateResult = await PATCOGTFSUpdateService.shared.updateIfNeeded(currentFeed: currentFeed)
            guard !Task.isCancelled else { return }
            if case .updated = updateResult {
                store.load()
                applyCachedSpecialSchedules()
                onUpdated(true)
                onUpdated(false)
                onReload("Automatic schedule update")
            } else if case .current = updateResult {
                // An unchanged successful download still advances the schedule-check timestamp.
                store.load()
                applyCachedSpecialSchedules()
            }
        }

    }

    func applyCachedSpecialSchedules() {
        let now = Date()
        var dates = [now]
        if let yesterday = patcoCalendar.date(byAdding: .day, value: -1, to: now) {
            dates.append(yesterday)
        }
        if let tomorrow = patcoCalendar.date(byAdding: .day, value: 1, to: now) {
            dates.append(tomorrow)
        }
        if !isViewingToday {
            dates.append(selectedScheduleDate)
            if let previousSelectedDay = patcoCalendar.date(byAdding: .day, value: -1, to: selectedScheduleDate) {
                dates.append(previousSelectedDay)
            }
        }
        // Replacing the store's schedules must not invalidate a future overnight reminder.
        for night in [lateNightPreview, LastTrainReminder.shared.plan?.night].compactMap({ $0 }) {
            let window = NightServiceWindow(now: night)
            dates.append(contentsOf: [-1, 0, 1].compactMap {
                patcoCalendar.date(byAdding: .day, value: $0, to: window.start)
            })
        }
        let schedules = SharedSpecialScheduleCache.schedules(matching: dates, calendar: patcoCalendar)
        store.applySpecialSchedules(schedules)
    }

    @MainActor
    func checkFutureSpecialSchedule(for date: Date, onUpdated: () -> Void) async {
        isCheckingFutureSpecialSchedule = true
        futureSpecialScheduleCheckFailed = false
        let result = await SharedSpecialScheduleCache.refreshIfNeeded(from: date, calendar: patcoCalendar)
        guard !Task.isCancelled, patcoCalendar.isDate(selectedScheduleDate, inSameDayAs: date) else { return }
        applyCachedSpecialSchedules()
        onUpdated()
        futureSpecialScheduleCheckFailed = result.selectedDateFailed
        isCheckingFutureSpecialSchedule = false
    }

}
