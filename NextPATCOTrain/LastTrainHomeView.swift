import SwiftUI
import Combine
import UserNotifications

@MainActor @Observable
final class DepartureReminders {
    static let shared = DepartureReminders()
    private let storageKey = "departureReminders.v1"
    private(set) var plans: [DepartureReminderPlan] = []
    private(set) var isSaving = false
    private var feedback: (plan: DepartureReminderPlan, text: String, until: Date)?
    private var savingPlan: DepartureReminderPlan?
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
    func current(_ kind: DepartureReminderPlan.Kind) -> DepartureReminderPlan? {
        plans.first { $0.kind == kind && $0.fireDate > Date() }
    }
    func message(for departure: Departure, at now: Date) -> String? {
        guard let feedback, feedback.plan.selectionKey == DepartureReminderPlan.selectionKey(for: departure),
              now < feedback.until else { return nil }
        return feedback.text
    }
    func clearFeedback() { feedback = nil }
    func isSaving(for departure: Departure) -> Bool {
        savingPlan?.selectionKey == DepartureReminderPlan.selectionKey(for: departure)
    }
    func dismiss(_ departure: Departure) {
        if isSaving(for: departure) { revision = UUID() }
        if feedback?.plan.selectionKey == DepartureReminderPlan.selectionKey(for: departure) { clearFeedback() }
    }
    private func report(_ text: String, for plan: DepartureReminderPlan, seconds: Double = 8) {
        feedback = (plan, text, min(plan.fireDate, Date().addingTimeInterval(seconds)))
    }
    private func removeRequest(_ id: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }
    func cancel(_ plan: DepartureReminderPlan, announce: Bool = true) {
        guard plans.contains(plan) else { return }
        if savingPlan?.selectionKey == plan.selectionKey && savingPlan?.kind == plan.kind { revision = UUID() }
        let key = identifier(plan.kind)
        removeRequest(UserDefaults.standard.string(forKey: key) ?? key)
        UserDefaults.standard.removeObject(forKey: key)
        plans.removeAll { $0 == plan }
        persist()
        if feedback?.plan.selectionKey == plan.selectionKey { clearFeedback() }
        if announce { report("Reminder removed", for: plan, seconds: 3) }
    }
    func select(_ departure: Departure) {
        // Browsing another train must not cancel already enabled reminders.
        // Invalidate an in-flight permission request even before a plan has been saved.
        revision = UUID()
        clearFeedback()
    }
    func endTrip(departure: Date, origin: String, destination: String) {
        func matches(_ plan: DepartureReminderPlan) -> Bool {
            plan.departure == departure && plan.origin == origin && plan.destination == destination
        }
        if let savingPlan, matches(savingPlan) { revision = UUID() }
        if let feedback, matches(feedback.plan) { clearFeedback() }
        for plan in plans where matches(plan) { cancel(plan, announce: false) }
    }
    func save(_ plan: DepartureReminderPlan, replacing expected: DepartureReminderPlan?) {
        guard !isSaving else { return }
        let now = Date()
        let previous = expected.flatMap { $0.fireDate > now ? $0 : nil }
        guard current(plan.kind) == previous else {
            report("The existing reminder changed. Review it again.", for: plan)
            return
        }
        guard plan.canSchedule(at: now) else {
            if let previous {
                report("That time has passed. Your reminder was not changed.", for: previous)
            }
            return
        }
        clearFeedback()
        isSaving = true
        savingPlan = plan
        let token = revision
        Task { await schedule(plan, token: token) }
    }
    private func schedule(_ plan: DepartureReminderPlan, token: UUID) async {
        defer { isSaving = false; savingPlan = nil }
        guard token == revision else { return }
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
            guard permitted else { report("Notifications are disabled. Enable them in Settings to set a reminder.", for: plan); return }
            guard plan.canSchedule(at: Date()) else { return }
            let content = UNMutableNotificationContent()
            content.title = plan.kind == .leave ? "Time to get ready for PATCO" : "PATCO scheduled departure soon"
            content.body = plan.kind == .leave
                ? "Leave by about \(PATCOClock.timeText(plan.leaveBy!)) for your \(PATCOClock.timeText(plan.departure)) train from \(plan.origin). Based on the estimate when you set this reminder; check for changes."
                : "Your selected train from \(plan.origin) to \(plan.destination) is scheduled to depart at \(PATCOClock.timeText(plan.departure)). Check PATCO for service changes."
            content.sound = .default
            // Stage separately so a switch during add cannot erase the previous reminder.
            let key = identifier(plan.kind)
            let requestID = key + "." + UUID().uuidString
            try await center.add(.init(identifier: requestID, content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: plan.fireDate.timeIntervalSinceNow, repeats: false)))
            guard token == revision else { removeRequest(requestID); return }
            removeRequest(UserDefaults.standard.string(forKey: key) ?? key)
            UserDefaults.standard.set(requestID, forKey: key)
            plans.removeAll { $0.kind == plan.kind }
            plans.append(plan)
            UserDefaults.standard.set(plan.minutesBefore, forKey: "departureReminderLead.\(plan.kind.rawValue)")
            persist()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            if token == revision { report("Could not set the reminder. Please try again.", for: plan) }
        }
    }
}

@MainActor @Observable
final class LastTrainReminder {
    static let shared = LastTrainReminder()
    static let expiredMessage = "The leave-by time has passed for this travel allowance. Check upcoming departures."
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
        message = nil
        isSaving = true
        defer { isSaving = false }
        do {
            guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
                message = "Notifications are disabled. Enable them in Settings to set a reminder."
                return
            }
            guard proposed.canSchedule(at: Date()) else {
                message = Self.expiredMessage
                return
            }
            guard let from = store.station(for: proposed.originID), let to = store.station(for: proposed.destinationID),
                  store.nightService(from: from, to: to, now: proposed.night)?.lastBeforeBreak?.departureDate == proposed.departureDate else {
                message = "The schedule changed. Check the departure time before setting a reminder."
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "Time to leave for PATCO"
            let travel = TrainCatchStatus.formattedDuration(minutes: proposed.travelMinutes)
            let buffer = TrainCatchStatus.formattedDuration(minutes: proposed.bufferMinutes)
            content.body = "\(origin) to \(destination): scheduled \(PATCOClock.timeText(proposed.departureDate)). Includes \(travel) travel and \(buffer) buffer. Check PATCO for changes."
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: proposed.reminderDate.timeIntervalSinceNow, repeats: false)
            try await UNUserNotificationCenter.current().add(.init(identifier: identifier, content: content, trigger: trigger))
            plan = proposed
            UserDefaults.standard.set(try JSONEncoder().encode(proposed), forKey: key)
            message = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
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
    @State private var confirmingReplacement = false
    @Environment(\.dynamicTypeSize) private var typeSize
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
                        PATCOSectionRule()
                        routeLine
                    }
                    if !overnightDepartures.isEmpty {
                        overnightDepartureSections(overnightDepartures)
                    } else if let verifiedService {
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
                    if origin == nil || destination == nil || originID == destinationID {
                        PlanningPanel { Text("Choose different boarding and destination stations.") }
                    } else if checking {
                        PlanningPanel { ProgressView("Checking overnight service…").font(.subheadline).frame(minHeight: 44) }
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
                    if let plan = reminder.plan, plan.reminderDate > now {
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
                confirmingReplacement = false
                showsReminderOptions = false
                reminder.message = nil
                reloadID = UUID()
            }
            .onChange(of: [originID, destinationID]) {
                confirmingReplacement = false
                showsReminderOptions = false
                reminder.message = nil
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

    private var routeLine: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            stationMenu("From", station: origin, selection: $originID, excluding: destinationID)
                .accessibilityIdentifier("lastTrain.from")
            Button {
                swap(&originID, &destinationID)
            } label: {
                Image(systemName: "arrow.left.arrow.right").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Reverse this trip")
            .accessibilityIdentifier("lastTrain.reverse")
            .disabled(originID == nil || destinationID == nil || originID == destinationID)
            stationMenu("To", station: destination, selection: $destinationID, excluding: originID)
                .accessibilityIdentifier("lastTrain.to")
        }
    }

    private func stationMenu(_ title: String, station: Station?, selection: Binding<Station.ID?>,
                             excluding: Station.ID?) -> some View {
        Menu {
            ForEach(schedule.store.stations.filter { $0.id != excluding }) { option in
                Button(option.name) { selection.wrappedValue = option.id }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(Color.patcoCharcoal)
                Text(station?.name ?? "Choose station").font(.subheadline.bold())
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }

    @ViewBuilder private func serviceSummary(_ service: NightServicePlan) -> some View {
        if let last = service.lastBeforeBreak, let resumes = service.resumesAt {
            PlanningPanel("Last train before the overnight break") {
                departureLink(last) {
                VStack(alignment: .leading, spacing: 5) {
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
                PATCOSectionRule()
                LabeledContent("Scheduled arrival") {
                    Text(PATCOClock.timeText(last.arrivalDate, relativeTo: last.departureDate)).planningTime()
                }
                PATCOSectionRule()
                VStack(alignment: .leading, spacing: 4) {
                        Text("Next departure after break")
                    Text(PATCOClock.accessibleTimeText(resumes, now: now)).planningTime()
                }
            }
        } else {
            PlanningPanel {
                PlanningEmptyMessage("No upcoming departures found in this overnight window.")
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
                            .foregroundStyle(Color.patcoCharcoal)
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
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens departure details")
    }

    private func reminderOptions(for last: Departure) -> some View {
        Group {
            Text("Manual late-night allowance").font(.headline)
            Text("Travel is your estimate, not live traffic. Station time covers parking, getting to the platform and boarding. This reminder starts with 10 minutes, separate from your route preferences.")
                .font(.footnote).foregroundStyle(.secondary)
            Stepper("Travel to station: \(TrainCatchStatus.formattedDuration(minutes: travelMinutes))",
                    value: $travelMinutes, in: 0...120, step: 5)
            Stepper("At station: \(TrainCatchStatus.formattedDuration(minutes: bufferMinutes))",
                    value: $bufferMinutes, in: 5...60)
            Menu("Use route station time") {
                ForEach([false, true], id: \.self) { driving in
                    let minutes = SharedRouteStationTime.minutes(for: last, driving: driving)
                    let duration = TrainCatchStatus.formattedDuration(minutes: minutes)
                    let mode = driving ? "Driving" : "Walking"
                    Button(minutes < 5 ? "\(mode): \(duration) · Use 5 min minimum" : "\(mode): Use \(duration)") {
                        bufferMinutes = max(5, minutes)
                    }
                }
            }
            Text("Late-night minimum: 5 min. Changes here won’t change your route preferences.")
                .font(.footnote).foregroundStyle(.secondary)
            let proposed = LastTrainReminderPlan(originID: last.origin.id, destinationID: last.destination.id,
                night: evening, departureDate: last.departureDate, travelMinutes: travelMinutes, bufferMinutes: bufferMinutes)
            Text("Leave by \(PATCOClock.accessibleTimeText(proposed.reminderDate, now: now))")
            let existing = reminder.plan.flatMap { $0.reminderDate > now ? $0 : nil }
            let save: () -> Void = {
                Task { await reminder.save(proposed, origin: last.origin.name, destination: last.destination.name, store: schedule.store) }
            }
            Button {
                if existing != nil { confirmingReplacement = true } else { save() }
            } label: {
                Label(reminder.isSaving ? "Setting reminder..." : existing == nil ? "Set leave-by reminder" : "Replace leave-by reminder", systemImage: "bell.badge")
            }
            .buttonStyle(PATCOPrimaryButtonStyle())
            .disabled(reminder.isSaving || !proposed.canSchedule(at: now))
            .accessibilityIdentifier("lastTrain.remind")
            .alert("Replace leave-by reminder?", isPresented: $confirmingReplacement, presenting: existing) { _ in
                Button("Keep", role: .cancel) {}
                Button("Replace") { save() }
            } message: { old in
                Text("Replace the reminder for \(schedule.store.station(for: old.originID)?.name ?? old.originID) to \(schedule.store.station(for: old.destinationID)?.name ?? old.destinationID) at \(PATCOClock.accessibleTimeText(old.reminderDate)) with one at \(PATCOClock.accessibleTimeText(proposed.reminderDate))?")
            }
            if !proposed.canSchedule(at: now) {
                Text(LastTrainReminder.expiredMessage).font(.footnote)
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
