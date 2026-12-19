import SwiftUI
import Combine
import UserNotifications

@MainActor @Observable
final class DepartureReminders {
    static let shared = DepartureReminders()
    private let storageKey = "departureReminders.v1"
    private(set) var plans: [DepartureReminderPlan] = []
    private(set) var isSaving = false
    var message: String?
    private var revision = UUID()
    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey) {
            plans = (try? JSONDecoder().decode([DepartureReminderPlan].self, from: data)) ?? []
        }
    }
    private func identifier(_ kind: DepartureReminderPlan.Kind) -> String { "patco.selected-train.\(kind.rawValue)" }
    func preferredMinutes(_ kind: DepartureReminderPlan.Kind) -> Int {
        let key = "departureReminderLead.\(kind.rawValue)"
        guard UserDefaults.standard.object(forKey: key) != nil else { return 5 }
        return min(15, max(0, UserDefaults.standard.integer(forKey: key)))
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(plans) { UserDefaults.standard.set(data, forKey: storageKey) }
    }
    func active(_ kind: DepartureReminderPlan.Kind, for departure: Departure) -> DepartureReminderPlan? {
        plans.first { $0.kind == kind && $0.selectionKey == DepartureReminderPlan.selectionKey(for: departure) && $0.fireDate > Date() }
    }
    func cancel(_ kind: DepartureReminderPlan.Kind) {
        revision = UUID()
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier(kind)])
        center.removeDeliveredNotifications(withIdentifiers: [identifier(kind)])
        plans.removeAll { $0.kind == kind }
        persist()
    }
    func cancelAll() { for kind in DepartureReminderPlan.Kind.allCases { cancel(kind) } }
    func select(_ departure: Departure) {
        // Browsing another train must not cancel already enabled reminders.
        // Invalidate an in-flight permission request even before a plan has been saved.
        revision = UUID()
    }
    func endTrip(departure: Date, origin: String, destination: String) {
        revision = UUID()
        if plans.contains(where: { $0.departure == departure && $0.origin == origin && $0.destination == destination }) { cancelAll() }
    }
    func save(_ plan: DepartureReminderPlan) async {
        guard !isSaving, plan.canSchedule(at: Date()) else {
            message = "The reminder time has passed or the time to the station is unavailable."
            return
        }
        isSaving = true
        let token = revision
        defer { isSaving = false }
        let center = UNUserNotificationCenter.current()
        do {
            let settings = await center.notificationSettings()
            guard token == revision else { return }
            let permitted: Bool
            if settings.authorizationStatus == .notDetermined {
                permitted = try await center.requestAuthorization(options: [.alert, .sound])
            } else {
                permitted = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
            }
            guard token == revision else { return }
            guard permitted else { message = "Notifications are disabled. Enable them in Settings to set a reminder."; return }
            guard plan.canSchedule(at: Date()) else { message = "The reminder time has passed."; return }
            let content = UNMutableNotificationContent()
            content.title = plan.kind == .leave ? "Time to get ready for PATCO" : "PATCO scheduled departure soon"
            content.body = plan.kind == .leave
                ? "Leave by about \(PATCOClock.timeText(plan.leaveBy!)) for your \(PATCOClock.timeText(plan.departure)) train from \(plan.origin). Based on the estimate when you set this reminder; check for changes."
                : "Your selected train from \(plan.origin) to \(plan.destination) is scheduled to depart at \(PATCOClock.timeText(plan.departure)). Check PATCO for service changes."
            content.sound = .default
            try await center.add(.init(identifier: identifier(plan.kind), content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: plan.fireDate.timeIntervalSinceNow, repeats: false)))
            guard token == revision else { center.removePendingNotificationRequests(withIdentifiers: [identifier(plan.kind)]); return }
            plans.removeAll { $0.kind == plan.kind }
            plans.append(plan)
            UserDefaults.standard.set(plan.minutesBefore, forKey: "departureReminderLead.\(plan.kind.rawValue)")
            persist()
            message = "Reminder set for \(PATCOClock.accessibleTimeText(plan.fireDate))."
        } catch { message = "Could not set the reminder. Please try again." }
    }
}

@MainActor @Observable
final class LastTrainReminder {
    static let shared = LastTrainReminder()
    private let identifier = "patco.last-train-home"
    private let key = "lastTrainHomeReminder"
    private(set) var plan: LastTrainReminderPlan?
    var message: String?
    private(set) var isSaving = false

    private init() {
        if let data = UserDefaults.standard.data(forKey: key) {
            plan = try? JSONDecoder().decode(LastTrainReminderPlan.self, from: data)
        }
    }

    func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
        plan = nil
        UserDefaults.standard.removeObject(forKey: key)
    }

    func save(_ proposed: LastTrainReminderPlan, origin: String, destination: String, store: PATCOScheduleStore) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
                message = "Notifications are disabled. Enable them in Settings to set a reminder."
                return
            }
            guard proposed.canSchedule(at: Date()) else {
                message = "The leave-by time has passed. Choose an earlier train or reduce the travel allowance."
                return
            }
            guard let from = store.station(for: proposed.originID), let to = store.station(for: proposed.destinationID),
                  store.nightService(from: from, to: to, now: proposed.night)?.lastBeforeBreak?.departureDate == proposed.departureDate else {
                message = "The schedule changed. Check the departure time before setting a reminder."
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "Time to leave for PATCO"
            content.body = "\(origin) to \(destination): scheduled \(PATCOClock.timeText(proposed.departureDate)). Includes \(proposed.travelMinutes) min travel and \(proposed.bufferMinutes) min buffer. Check PATCO for changes."
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: proposed.reminderDate.timeIntervalSinceNow, repeats: false)
            try await UNUserNotificationCenter.current().add(.init(identifier: identifier, content: content, trigger: trigger))
            plan = proposed
            UserDefaults.standard.set(try JSONEncoder().encode(proposed), forKey: key)
            message = "Reminder set for \(PATCOClock.accessibleTimeText(proposed.reminderDate))."
        } catch {
            message = "Could not set the reminder. Please try again."
        }
    }

    func reconcile(with store: PATCOScheduleStore) {
        guard !isSaving, let plan else { return }
        guard plan.departureDate > Date() else { cancel(); return }
        guard let origin = store.station(for: plan.originID), let destination = store.station(for: plan.destinationID),
              let last = store.nightService(from: origin, to: destination, now: plan.night)?.lastBeforeBreak,
              last.departureDate == plan.departureDate else {
            cancel()
            message = "The last-train schedule changed or could not be confirmed. Your old reminder was removed; check the new time before setting another."
            return
        }
    }
}

struct LastTrainHomeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let schedule: HomeScheduleController
    @State var originID: Station.ID?
    @State var destinationID: Station.ID?
    let openDeparture: (Departure) -> Void
    @State private var travelMinutes = 15
    @State private var bufferMinutes = 10
    @State private var checking = true
    @State private var checkFailed = false
    @State private var now = Date()
    #if DEBUG && targetEnvironment(simulator)
    @State private var selectedEvening: Date? = ProcessInfo.processInfo.environment["PATCO_UI_EVENING"]
        .flatMap(Double.init).map { NightServiceWindow(now: Date(timeIntervalSince1970: $0)).start }
    #else
    @State private var selectedEvening: Date?
    #endif
    @State private var reloadID = UUID()
    private var calendar: Calendar { PATCOClock.calendar }
    private var tonight: Date { NightServiceWindow(now: now).start }
    private var evening: Date { max(selectedEvening ?? tonight, tonight) }
    @State private var reminder = LastTrainReminder.shared
    @State private var showsReminderOptions = false
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private var origin: Station? { originID.flatMap { schedule.store.station(for: $0) } }
    private var destination: Station? { destinationID.flatMap { schedule.store.station(for: $0) } }
    private var service: NightServicePlan? {
        guard let origin, let destination, originID != destinationID else { return nil }
        return schedule.store.nightService(from: origin, to: destination, now: evening)
    }

    var body: some View {
        let verifiedService = checking || checkFailed ? nil : service
        let overnightDepartures = verifiedService?.lastBeforeBreak == nil
            ? verifiedService?.upcomingOvernightDepartures(at: now) ?? [] : []
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    PlanningPanel("Evening") {
                        let first = calendar.startOfDay(for: tonight)
                        let feedEnd = schedule.store.scheduleFeedEndDate ?? first
                        let lastEvening = calendar.date(byAdding: .day, value: -1, to: feedEnd) ?? first
                        let lastDay = max(first, calendar.startOfDay(for: min(lastEvening, schedule.lastSelectableScheduleDate)))
                        DatePicker(evening == tonight ? "Tonight" : "Date", selection: Binding(
                            get: { calendar.startOfDay(for: evening) },
                            set: { date in
                                selectedEvening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: date)
                            }
                        ), in: first...lastDay, displayedComponents: .date)
                        .environment(\.timeZone, calendar.timeZone)
                        .accessibilityIdentifier("lastTrain.date")
                    }
                    if let verifiedService, overnightDepartures.isEmpty {
                        serviceSummary(verifiedService)
                    }
                    if let last = verifiedService?.lastBeforeBreak, last.departureDate > now {
                        PlanningPanel {
                            DisclosureGroup(isExpanded: $showsReminderOptions) {
                                reminderOptions(for: last)
                            } label: {
                                Label("Leave-by reminder", systemImage: "bell")
                            }
                        }
                    }
                    PlanningPanel("Route") {
                        PlanningStationPicker(title: "From", selection: $originID,
                                              stations: schedule.store.stations, excluding: destinationID)
                            .accessibilityIdentifier("lastTrain.from")
                        Divider()
                        PlanningStationPicker(title: "To", selection: $destinationID,
                                              stations: schedule.store.stations, excluding: originID)
                            .accessibilityIdentifier("lastTrain.to")
                        Divider()
                        Button {
                            swap(&originID, &destinationID)
                        } label: { Label("Reverse this trip", systemImage: "arrow.left.arrow.right").fontWeight(.semibold) }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("lastTrain.reverse")
                        .disabled(originID == nil || destinationID == nil || originID == destinationID)
                    }
                    if !overnightDepartures.isEmpty {
                        overnightDepartureSections(overnightDepartures)
                    }
                    if origin == nil || destination == nil || originID == destinationID {
                        PlanningPanel { Text("Choose different boarding and destination stations.") }
                    } else if checking {
                        PlanningPanel { ProgressView("Checking overnight service...") }
                    } else if checkFailed {
                        PlanningPanel {
                            Text("Could not verify special schedules for this evening. Last-train reminders are unavailable until the check succeeds.")
                            Button("Retry") { reloadID = UUID() }
                                .buttonStyle(PATCOPrimaryButtonStyle())
                        }
                    } else if verifiedService == nil {
                        PlanningPanel {
                            Text("The timetable is incomplete or unconfirmed for this evening and the following morning.")
                            Link("Check PATCO's schedules", destination: URL(string: "https://www.ridepatco.org/schedules/schedules.asp")!)
                        }
                    }
                    if let plan = reminder.plan, plan.departureDate > now {
                        PlanningPanel("Saved reminder") {
                            Text("\(schedule.store.station(for: plan.originID)?.name ?? plan.originID) to \(schedule.store.station(for: plan.destinationID)?.name ?? plan.destinationID)")
                            Text("Leave by \(PATCOClock.accessibleTimeText(plan.reminderDate, now: now))")
                            Button("Remove reminder", role: .destructive) { reminder.cancel(); reminder.message = nil }
                                .disabled(reminder.isSaving)
                        }
                    }
                    if let message = reminder.message {
                        PlanningPanel { Text(message).font(.footnote) }
                    }
                }
                .padding(.vertical, 16)
            }
            .patcoSheetSurface()
            .navigationTitle("Late-night trains")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PATCOCloseButton(label: "Close late-night trains") { dismiss() }
                }.patcoFlatToolbar()
            }
            .onChange(of: evening) {
                checking = true
                showsReminderOptions = false
                reminder.message = nil
                reloadID = UUID()
            }
            .task(id: reloadID) { await refresh() }
            .onReceive(timer) { now = $0 }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { reloadID = UUID() }
            }
        }
        .tint(Color.patcoWine)
        .environment(\.colorScheme, .light)
        .presentationBackground(Color.patcoHeader)
    }

    @ViewBuilder private func serviceSummary(_ service: NightServicePlan) -> some View {
        if let last = service.lastBeforeBreak, let resumes = service.resumesAt {
            PlanningPanel("Last train before the overnight break") {
                departureLink(last) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(last.origin.name) → \(last.destination.name)")
                        .font(.headline)
                    Text(last.departureDate, format: Date.FormatStyle(timeZone: PATCOClock.calendar.timeZone)
                        .weekday(.wide).month(.abbreviated).day())
                        .patcoMenuDescription()
                    Text(PATCOClock.timeText(last.departureDate))
                        .font(.title.bold().monospacedDigit()).foregroundStyle(Color.patcoWine)
                        .accessibilityLabel("Scheduled departure \(PATCOClock.timeText(last.departureDate))")
                        .accessibilityIdentifier("lastTrain.departure")
                    if last.departureDate <= now {
                        Text("Scheduled departure has passed")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                }
                .accessibilityIdentifier("lastTrain.lastOption")
                Divider()
                LabeledContent("Scheduled arrival") {
                    Text(PATCOClock.timeText(last.arrivalDate, relativeTo: last.departureDate)).planningTime()
                }
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                        Text("Next departure after break")
                    Text(PATCOClock.accessibleTimeText(resumes, now: now)).planningTime()
                }
            }
        } else {
            PlanningPanel {
                Text("No upcoming departures found in this overnight window.")
                Link("PATCO schedules", destination: URL(string: "https://www.ridepatco.org/schedules/schedules.asp")!)
            }
        }
    }

    private func overnightDepartureSections(_ departures: [Departure]) -> some View {
        let calendar = PATCOClock.calendar
        let groups = Dictionary(grouping: departures) { calendar.startOfDay(for: $0.departureDate) }
        let dates = groups.keys.sorted()
        return ForEach(dates, id: \.self) { date in
            VStack(alignment: .leading, spacing: 4) {
                if date == dates.first {
                        Text("Scheduled overnight departures")
                            .accessibilityIdentifier("lastTrain.overnightSummary")
                    }
                    Text(date, format: Date.FormatStyle(timeZone: calendar.timeZone)
                        .weekday(.wide).month(.abbreviated).day())
            }
            .font(.headline).foregroundStyle(.white).padding(.horizontal, 16)
            PlanningPanel {
                ForEach(groups[date] ?? []) { departure in
                    departureLink(departure) {
                    HStack {
                        Text(PATCOClock.timeText(departure.departureDate))
                            .planningTime()
                        Spacer(minLength: 8)
                        Text("Arrives \(PATCOClock.timeText(departure.arrivalDate, relativeTo: departure.departureDate))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    }
                    .accessibilityIdentifier("lastTrain.overnightDeparture")
                }
            }
        }
    }

    private func departureLink<Content: View>(_ train: Departure, @ViewBuilder content: () -> Content) -> some View {
        Button { openDeparture(train) } label: {
            HStack {
                content()
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens departure details")
    }

    private func reminderOptions(for last: Departure) -> some View {
        Group {
            Stepper("Travel to station: \(travelMinutes) min", value: $travelMinutes, in: 0...120, step: 5)
            Stepper("Platform buffer: \(bufferMinutes) min", value: $bufferMinutes, in: 5...60, step: 5)
            let proposed = LastTrainReminderPlan(originID: last.origin.id, destinationID: last.destination.id,
                night: evening, departureDate: last.departureDate, travelMinutes: travelMinutes, bufferMinutes: bufferMinutes)
            Text("Leave by \(PATCOClock.accessibleTimeText(proposed.reminderDate, now: now))")
            Button {
                Task { await reminder.save(proposed, origin: last.origin.name, destination: last.destination.name, store: schedule.store) }
            } label: {
                Label(reminder.isSaving ? "Setting reminder..." : reminder.plan == nil ? "Set leave-by reminder" : "Replace leave-by reminder", systemImage: "bell.badge")
            }
            .buttonStyle(PATCOPrimaryButtonStyle())
            .disabled(reminder.isSaving || !proposed.canSchedule(at: now))
            .accessibilityIdentifier("lastTrain.remind")
            if !proposed.canSchedule(at: now) {
                Text("The leave-by time has passed for this travel allowance.").font(.footnote)
            }
            Text("Time to the station is your allowance. Recheck before leaving; reminders do not receive background schedule updates.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func refresh() async {
        guard !Task.isCancelled else { return }
        checking = true
        now = Date()
        let window = NightServiceWindow(now: evening)
        let result = await SharedSpecialScheduleCache.refreshIfNeeded(from: window.start, calendar: PATCOClock.calendar, force: true)
        guard !Task.isCancelled, window.start == evening else { return }
        schedule.lateNightPreview = window.start
        schedule.applyCachedSpecialSchedules()
        checkFailed = result.failed
        checking = false
        if !checkFailed, let plan = reminder.plan, NightServiceWindow(now: plan.night).start == evening {
            reminder.reconcile(with: schedule.store)
        }
    }
}
