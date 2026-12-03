import SwiftUI
import Combine
import UserNotifications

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
    @State var originID: String
    @State var destinationID: String
    @State private var travelMinutes = 15
    @State private var bufferMinutes = 10
    @State private var checking = true
    @State private var checkFailed = false
    @State private var now = Date()
    @State private var reminder = LastTrainReminder.shared
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private var origin: Station? { schedule.store.station(for: originID) }
    private var destination: Station? { schedule.store.station(for: destinationID) }
    private var service: NightServicePlan? {
        guard let origin, let destination, originID != destinationID else { return nil }
        return schedule.store.nightService(from: origin, to: destination, now: now)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("From", selection: $originID) {
                        ForEach(schedule.store.stations) { Text($0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("lastTrain.from")
                    Picker("To", selection: $destinationID) {
                        ForEach(schedule.store.stations) { Text($0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("lastTrain.to")
                    Button {
                        swap(&originID, &destinationID)
                    } label: { Label("Reverse this trip", systemImage: "arrow.left.arrow.right") }
                    .accessibilityIdentifier("lastTrain.reverse")
                }

                if let plan = reminder.plan, plan.departureDate > now {
                    Section("Saved reminder") {
                        Text("\(schedule.store.station(for: plan.originID)?.name ?? plan.originID) to \(schedule.store.station(for: plan.destinationID)?.name ?? plan.destinationID)")
                        Text("Leave by \(PATCOClock.accessibleTimeText(plan.reminderDate, now: now))")
                        Button("Remove reminder", role: .destructive) { reminder.cancel(); reminder.message = nil }
                            .disabled(reminder.isSaving)
                    }
                }
                if let message = reminder.message {
                    Section { Text(message).font(.footnote) }
                }

                if checking {
                    Section { ProgressView("Checking tonight and after midnight...") }
                } else if checkFailed {
                    Section {
                        Text("Could not verify tonight's special schedules. Last-train reminders are unavailable until the check succeeds.")
                        Button("Retry") { Task { await refresh() } }
                    }
                } else if originID == destinationID {
                    Section { Text("Choose different boarding and destination stations.") }
                } else if let service {
                    serviceSections(service)
                } else {
                    Section {
                        Text("The available timetable does not fully cover tonight, or contains unconfirmed overnight times.")
                        Link("Check PATCO's schedules", destination: URL(string: "https://www.ridepatco.org/schedules/schedules.asp")!)
                    }
                }

            }
            .navigationTitle("Last train tonight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await refresh() }
            .onReceive(timer) { now = $0 }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await refresh() } }
            }
        }
        .tint(Color.patcoWine)
        .environment(\.colorScheme, .light)
    }

    @ViewBuilder private func serviceSections(_ service: NightServicePlan) -> some View {
        if let last = service.lastBeforeBreak, let resumes = service.resumesAt {
            Section("Last scheduled train before overnight break") {
                Text(PATCOClock.accessibleTimeText(last.departureDate, now: now))
                    .font(.title3.bold())
                    .accessibilityIdentifier("lastTrain.departure")
                Text("From \(last.origin.name) to \(last.destination.name)")
                Text("Next scheduled departure: \(PATCOClock.accessibleTimeText(resumes, now: now)).")
                    .font(.footnote)
                if last.departureDate <= now {
                    Label("Scheduled departure has passed", systemImage: "exclamationmark.triangle")
                } else {
                    Stepper("Travel to station: \(travelMinutes) min", value: $travelMinutes, in: 0...120, step: 5)
                    Stepper("Platform buffer: \(bufferMinutes) min", value: $bufferMinutes, in: 5...60, step: 5)
                    let proposed = LastTrainReminderPlan(originID: originID, destinationID: destinationID,
                        night: now, departureDate: last.departureDate, travelMinutes: travelMinutes, bufferMinutes: bufferMinutes)
                    Text("Leave by \(PATCOClock.accessibleTimeText(proposed.reminderDate, now: now))")
                    Button {
                        Task { await reminder.save(proposed, origin: last.origin.name, destination: last.destination.name, store: schedule.store) }
                    } label: {
                        Label(reminder.isSaving ? "Setting reminder..." : reminder.plan == nil ? "Set leave-by reminder" : "Replace leave-by reminder", systemImage: "bell.badge")
                    }
                    .disabled(reminder.isSaving || !proposed.canSchedule(at: now))
                    .accessibilityIdentifier("lastTrain.remind")
                    if !proposed.canSchedule(at: now) {
                        Text("The leave-by time has passed for this travel allowance.").font(.footnote)
                    }
                }
                Text("Scheduled, not live. Travel time is your allowance. Recheck before leaving; reminders do not receive background schedule updates.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            Section {
                Text(service.departures.isEmpty ? "No evening or overnight departures found for this route." : "No overnight timetable break of 90 minutes or more found. Check PATCO schedules for service times.")
                Link("PATCO schedules", destination: URL(string: "https://www.ridepatco.org/schedules/schedules.asp")!)
            }
        }
    }

    private func refresh() async {
        guard !Task.isCancelled else { return }
        checking = true
        now = Date()
        let window = NightServiceWindow(now: now)
        let result = await SharedSpecialScheduleCache.refreshIfNeeded(from: window.start, calendar: PATCOClock.calendar, force: true)
        guard !Task.isCancelled else { return }
        let dates = [-1, 0, 1].compactMap { PATCOClock.calendar.date(byAdding: .day, value: $0, to: window.start) }
        schedule.store.applySpecialSchedules(SharedSpecialScheduleCache.schedules(matching: dates, calendar: PATCOClock.calendar))
        checkFailed = result.failed
        checking = false
        if !checkFailed { reminder.reconcile(with: schedule.store) }
    }
}
