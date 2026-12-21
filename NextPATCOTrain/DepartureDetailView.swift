import ActivityKit
import CoreLocation
import SwiftUI

#if DEBUG && targetEnvironment(simulator)
@MainActor
enum ArrivalScreenPreview {
    static let screen: TripDetailView = {
        let data = try! Data(contentsOf: Bundle.main.url(forResource: "patco_schedule", withExtension: "json")!)
        let store = PATCOScheduleStore(feed: try! JSONDecoder().decode(PATCOFeed.self, from: data))
        let origin = store.stations.first { $0.name == "Ashland" }!
        let destination = store.stations.first { $0.name == "15/16th and Locust" }!
        let now = Date(timeIntervalSince1970: ProcessInfo.processInfo.environment["PATCO_UI_NOW"].flatMap(Double.init)
            ?? floor(Date().timeIntervalSince1970))
        let template = store.departures(from: origin, to: destination, after: now, limit: 1).first!
        let times = template.trip.stopTimes.filter {
            $0.sequence >= template.originTime.sequence && $0.sequence <= template.destinationTime.sequence
        }.sorted { $0.sequence < $1.sequence }
        let anchorIndex = ProcessInfo.processInfo.arguments.contains("-waitingForDeparturePreview")
            ? 0 : max(1, times.count - 4)
        let beforeTrip = ProcessInfo.processInfo.arguments.contains("-beforeTripTrackingPreview")
        let start = now.addingTimeInterval(beforeTrip ? 38 * 60 : -240 - Double(anchorIndex) * 120)
        let formatter = DateFormatter()
        formatter.timeZone = PATCOClock.calendar.timeZone
        formatter.dateFormat = "HH:mm:ss"
        let previewTimes = times.enumerated().map { index, stop in
            let time = formatter.string(from: start.addingTimeInterval(Double(index) * 120))
            return StopTime(stopId: stop.stopId, arrival: time, departure: time, sequence: stop.sequence)
        }
        let trip = Trip(id: "arrival-preview", serviceId: template.trip.serviceId, headsign: template.trip.headsign,
            directionId: template.trip.directionId, bikesAllowed: true, wheelchairAccessible: true, stopTimes: previewTimes)
        let end = start.addingTimeInterval(Double(times.count - 1) * 120)
        let departure = Departure(trip: trip, origin: origin, destination: destination,
            originTime: previewTimes.first!, destinationTime: previewTimes.last!, serviceDate: PATCOClock.calendar.startOfDay(for: start),
            departureDate: start, arrivalDate: end, routeSequenceIndex: 0, isSpecialSchedule: false,
            isRemovedBySpecialSchedule: false, scheduleAdjustment: nil)
        let stops = previewTimes.map { TripDetailStop(station: store.station(for: $0.stopId)!, stopTime: $0) }
        if ProcessInfo.processInfo.arguments.contains("-journeyUITests") {
            Task { @MainActor in
                await TripProgressStore.shared.synchronize()
                if await SharedStorageExecutor.run({ SharedRouteCoordinator.current() }) == nil {
                    TripProgressStore.shared.installArrivalPreview(departure: departure, stops: stops, anchorIndex: anchorIndex, now: now)
                    let session = TripProgressStore.shared.session
                    let progress = TripProgressStore.shared.progress
                    await SharedStorageExecutor.run {
                        if let route = SharedRouteCoordinator.commit(originId: origin.id, destinationId: destination.id, manual: true) {
                            if let session {
                                _ = SharedRouteCoordinator.beginJourney(session, expectedRevision: route.revision)
                                _ = SharedRouteCoordinator.saveJourneyProgress(progress, key: session.key)
                            }
                        }
                    }
                }
                await TripProgressStore.shared.synchronize()
            }
        } else {
            Task { @MainActor in
                await TripProgressStore.shared.synchronize()
                TripProgressStore.shared.installArrivalPreview(departure: departure, stops: stops, anchorIndex: anchorIndex, now: now)
            }
        }
        let provider = ProcessInfo.processInfo.arguments.contains("-journeyUITests")
            ? LocationProvider(manager: PreviewLocationManager()) : LocationProvider()
        if ProcessInfo.processInfo.arguments.contains("-weakArrivalPreview") {
            provider.receivedLocations([CLLocation(coordinate: destination.coordinate, altitude: 0,
                horizontalAccuracy: 1414, verticalAccuracy: -1, course: -1, speed: -1, timestamp: now)])
        }
        if ProcessInfo.processInfo.arguments.contains("-phoneLocationPreview") {
            provider.receivedLocations([CLLocation(coordinate: origin.coordinate, altitude: 0,
                horizontalAccuracy: 15, verticalAccuracy: 1, timestamp: now)])
        }
        if ProcessInfo.processInfo.arguments.contains("-trainSpeedPreview"),
           let shape = PATCOTrackGeometry.bundled?.shapes.first, !shape.isEmpty {
            let point = shape[shape.count / 2]
            provider.receivedLocations([CLLocation(coordinate: .init(latitude: point[0], longitude: point[1]),
                altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 1, course: 0, courseAccuracy: 1,
                speed: 20, speedAccuracy: 1, timestamp: Date())])
        }
        return TripDetailView(departure: departure, stops: stops, locationProvider: provider,
                              nextDeparture: beforeTrip ? store.departures(from: origin, to: destination,
                                  after: start.addingTimeInterval(1), limit: 1).first : nil,
                              catchStatusAt: { date in
                                  beforeTrip ? .comfortable(travelMinutes: 25, mode: .driving,
                                      arrivalAtStationDate: date.addingTimeInterval(25 * 60),
                                      leaveByDate: start.addingTimeInterval(-28 * 60)) : nil
                              }, onArrived: {
                                  _ = await TripTrackingController.confirmArrival(departure: departure, locationProvider: provider)
                              }, onClose: {})
    }()
}

private final class PreviewLocationManager: LocationManaging {
    weak var delegate: CLLocationManagerDelegate?
    var authorizationStatus: CLAuthorizationStatus = ProcessInfo.processInfo.arguments.contains("-weakArrivalPreview")
        || ProcessInfo.processInfo.arguments.contains("-phoneLocationPreview")
        || ProcessInfo.processInfo.arguments.contains("-trainSpeedPreview") ? .authorizedWhenInUse : .denied
    var desiredAccuracy: CLLocationAccuracy = 0
    var distanceFilter: CLLocationDistance = 0
    var pausesLocationUpdatesAutomatically = true
    var allowsBackgroundLocationUpdates = false
    var showsBackgroundLocationIndicator = false
    func requestWhenInUseAuthorization() {}
    func requestLocation() {}
    func startUpdatingLocation() {}
    func stopUpdatingLocation() {}
}

#endif

private struct TrackingControlLayout: Equatable, Sendable {
    var frame: CGRect = .zero
    var isActive = false
}

struct TripDetailView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var tripProgress: TripProgressStore
    @ObservedObject private var bluetoothStationTest = BluetoothStationObserver.shared
    let departure: Departure
    let nextDeparture: Departure?
    let nextCatchStatusAt: (Date) -> TrainCatchStatus?
    let onNextArrived: () async -> Void
    var isNextTrainPreview = false
    @State private var showsNextTrain = false
    let stops: [TripDetailStop]
    let lineStations: [Station]
    let catchStatusAt: (Date) -> TrainCatchStatus?
    let hasRoutedEstimate: ((Date) -> Bool)?
    let onEditBuffer: (() -> Void)?
    let onRetryTravel: (() -> Void)?
    let onClose: () -> Void
    let onReturnToDepartures: () -> Void
    let completionButtonTitle: String
    let onArrived: () async -> Void
    let locationProvider: LocationProvider

    @State private var liveActivityMessage: String?
    @State private var reminders = DepartureReminders.shared
    private struct ReminderReview: Identifiable {
        let id = UUID()
        let proposed: DepartureReminderPlan
        let existing: DepartureReminderPlan?
    }
    @State private var pendingReminder: ReminderReview?
    @State private var showsReminders = false
    @State private var isLiveActivityShowing = false
    @State private var isCompletingTrip = false
    @State private var isChangingTracking = false
    @State private var showsArrivalConfirmation = false
    @State private var showsChangeTrainConfirmation = false
    @State private var completionFailed = false
    @AccessibilityFocusState private var completionFocused: Bool
    @State private var didCompleteTrip = false
    @State private var liveActivitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
    @State private var selectedStationInformation: StationInformationDestination?
    @State private var trackingControlLayout = TrackingControlLayout()
    @State private var pendingTrackingLayout: TrackingControlLayout?

    init(departure: Departure, stops: [TripDetailStop], lineStations: [Station] = [], locationProvider: LocationProvider,
         tripProgress: TripProgressStore = .shared,
         nextDeparture: Departure? = nil,
         nextCatchStatusAt: @escaping (Date) -> TrainCatchStatus? = { _ in nil },
         onNextArrived: @escaping () async -> Void = {},
         isNextTrainPreview: Bool = false,
         hasRoutedEstimate: ((Date) -> Bool)? = nil,
         onEditBuffer: (() -> Void)? = nil,
         onRetryTravel: (() -> Void)? = nil,
         catchStatusAt: @escaping (Date) -> TrainCatchStatus?, onArrived: @escaping () async -> Void = {},
         completionButtonTitle: String = "Return to departures",
         onReturnToDepartures: (() -> Void)? = nil,
         onClose: @escaping () -> Void) {
        self.tripProgress = tripProgress
        self.departure = departure
        self.nextDeparture = nextDeparture
        self.nextCatchStatusAt = nextCatchStatusAt
        self.onNextArrived = onNextArrived
        self.isNextTrainPreview = isNextTrainPreview
        self.stops = stops
        self.lineStations = lineStations
        self.hasRoutedEstimate = hasRoutedEstimate
        self.onEditBuffer = onEditBuffer
        self.onRetryTravel = onRetryTravel
        self.catchStatusAt = catchStatusAt
        self.onClose = onClose
        self.onReturnToDepartures = onReturnToDepartures ?? onClose
        self.completionButtonTitle = completionButtonTitle
        self.onArrived = onArrived
        self.locationProvider = locationProvider
    }

    private var presentation: TripDetailPresentation {
        TripDetailPresentation(departure: departure, stops: stops, session: tripProgress.session,
            tripKey: tripProgress.tripKey, progress: tripProgress.progress,
            bluetoothDetectedStations: BluetoothReleaseAvailability.isEnabled
                ? bluetoothStationTest.marks?.stations(for: tripProgress.session?.key) ?? [] : [],
            bluetoothArrivalDates: BluetoothReleaseAvailability.isEnabled
                && bluetoothStationTest.marks?.sessionKey == tripProgress.session?.key
                ? bluetoothStationTest.marks?.stations ?? [:] : [:])
    }

    private var bluetoothDetectedStations: Set<String> {
        guard BluetoothReleaseAvailability.isEnabled, presentation.hasTripProgress else { return [] }
        return bluetoothStationTest.marks?.stations(for: presentation.session?.key) ?? []
    }

    var body: some View {
        if isNextTrainPreview {
            detailPage
        } else {
            detailStack
        }
    }

    private var detailStack: some View {
        NavigationStack {
            detailPage
                .navigationDestination(isPresented: $showsNextTrain) {
                    if let nextDeparture {
                        TripDetailView(departure: nextDeparture, stops: detailStops(for: nextDeparture),
                            lineStations: lineStations, locationProvider: locationProvider,
                            tripProgress: tripProgress, isNextTrainPreview: true,
                            hasRoutedEstimate: hasRoutedEstimate, onEditBuffer: onEditBuffer, onRetryTravel: onRetryTravel, catchStatusAt: nextCatchStatusAt,
                            onArrived: onNextArrived, onReturnToDepartures: onReturnToDepartures) { showsNextTrain = false }
                    }
                }
        }
        .presentationBackground(Color.patcoHeader)
    }

    private var detailPage: some View {
        VStack(spacing: 0) {
            GeometryReader { viewport in
                ScrollViewReader { scroll in
                    ScrollView {
                      LiveTimeline(interval: 30) { now in
                        let onBoard = !didCompleteTrip && presentation.isUnderway(at: now)
                        VStack(alignment: .leading, spacing: 16) {
                            if isNextTrainPreview {
                                Label("Next train preview · Tracking unchanged", systemImage: "tram.fill")
                                    .font(.headline)
                            }
                            if didCompleteTrip {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Tracking ended").font(.headline)
                                        .accessibilityFocused($completionFocused)
                                    Button(completionButtonTitle, action: onClose)
                                        .buttonStyle(PATCOPrimaryButtonStyle())
                                }
                                .id("trip.completion")
                            }
                            TripJourneySummary(presentation: presentation, didCompleteTrip: didCompleteTrip,
                                               catchStatusAt: catchStatusAt,
                                               hasRoutedEstimate: hasRoutedEstimate,
                                               onEditBuffer: onEditBuffer, onRetryTravel: onRetryTravel,
                                               nextDeparture: nextDeparture,
                                               onViewNextDeparture: { showsNextTrain = true },
                                               onChangeTrain: { showsChangeTrainConfirmation = true },
                                               changingTracking: isChangingTracking || isCompletingTrip)
                            if onBoard { tripMap }
                            if onBoard && !dynamicTypeSize.isAccessibilitySize { tripStops }
                            VStack(alignment: .leading, spacing: 0) {
                                PATCOSectionRule()
                                if !isNextTrainPreview && !didCompleteTrip {
                                    Text("Trip options").font(.headline).accessibilityAddTraits(.isHeader).padding(.top, 12)
                                    liveActivityControls
                                    PATCOSectionRule()
                                    reminderControls
                                }
                                TripFareSummary(departure: departure) { selectedStationInformation = $0 }
                                if !onBoard { Divider() }
                            }
                            if !onBoard { tripMap }
                            if !onBoard || dynamicTypeSize.isAccessibilitySize { tripStops }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
                        .padding(.bottom, 30)
                        .patcoBrandedPanel()
                        .padding(.vertical, 16)
                      }
                    }
                    #if DEBUG && targetEnvironment(simulator)
                    .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-arrivalStopsPreview") ? .bottom : .top)
                    #endif
                    .onChange(of: didCompleteTrip) { _, completed in
                        guard completed else { return }
                        scroll.scrollTo("trip.completion", anchor: .top)
                        completionFocused = true
                    }
                    .onChange(of: trackingControlLayout) { _, layout in
                        guard let pending = pendingTrackingLayout,
                              pending.isActive == layout.isActive else { return }
                        pendingTrackingLayout = nil
                        let availableHeight = viewport.size.height - layout.frame.height
                        guard availableHeight > 0,
                              abs(layout.frame.minY - pending.frame.minY) > 0.5 else { return }
                        // scrollTo aligns the same fractional point in the control and viewport.
                        let anchor = min(1, max(0, pending.frame.minY / availableHeight))
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            scroll.scrollTo("trip.tracking.control", anchor: UnitPoint(x: 0, y: anchor))
                        }
                    }
                }
            }
            .coordinateSpace(name: "trip.details.viewport")
        }
        .background(PATCOHomeBackground())
        .navigationTitle(isNextTrainPreview ? "Next Train" : dynamicTypeSize.isAccessibilitySize ? "Details" : "Departure Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.patcoHeader, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar { detailToolbar }
        .alert("Change train?", isPresented: $showsChangeTrainConfirmation) {
            Button("Stop tracking", role: .destructive) {
                Task { await stopTracking(returnToDepartures: true) }
            }
            .accessibilityIdentifier("trip.mismatch.confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("trip.mismatch.cancel")
        } message: {
            Text("Tracking will stop and reminders for this train will be removed. Choose the correct train from Departures.")
        }
        .patcoDialog("End trip at \(departure.destination.name)?", isPresented: $showsArrivalConfirmation,
                     message: "Your location does not confirm arrival. This will end tracking and show return departures.",
                     confirm: "Mark as arrived", action: { Task { await completeTrip() } })
        .sheet(item: $selectedStationInformation) { destination in
            StationInformationSheet(destination: destination)
        }
        .sheet(item: $pendingReminder) { review in
            ReminderConfirmation(review: review, minutes: review.proposed.minutesBefore) { plan in
                pendingReminder = nil
                guard let plan, plan.selectionKey == DepartureReminderPlan.selectionKey(for: departure),
                      !didCompleteTrip, !departure.isRemovedBySpecialSchedule,
                      !(presentation.hasTripProgress && presentation.session?.completed == true) else { return }
                reminders.save(plan, replacing: review.existing)
            }
        }
        .task {
            refreshLiveActivityState()
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-arrivalScreenPreview") { return }
            #endif
            if !isNextTrainPreview, let location = locationProvider.currentLocation {
                Task { await tripProgress.record(location, stations: stops.map(\.station)) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: PATCOLiveActivityStarter.activityDidChangeNotification)) { _ in
            refreshLiveActivityState()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            refreshLiveActivityState()
        }
        .environment(\.colorScheme, .light)
    }

    @ViewBuilder
    private var tripMap: some View {
        TripRouteMap(presentation: presentation, location: locationProvider.currentLocation,
                     bluetoothDetectedStations: bluetoothDetectedStations) {
            tripSpeed
        }
    }

    private var tripStops: some View {
        TripStopTimeline(presentation: presentation, lineStations: lineStations, bluetoothDetectedStations: bluetoothDetectedStations,
                         onOpenStationInformation: { selectedStationInformation = $0 }) {
            arrivalAction
        }
    }

    private struct ReminderConfirmation: View {
        let review: ReminderReview
        @State var minutes: Int
        let finish: (DepartureReminderPlan?) -> Void

        var body: some View {
            let plan = review.proposed.withLeadMinutes(minutes)
            LiveTimeline(interval: 1) { now in
                let old = review.existing.flatMap { $0.fireDate > now ? $0 : nil }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let old {
                            Text("Replace the \(PATCOClock.timeText(old.departure)) reminder for \(old.origin)?")
                                .font(.title2.bold())
                            Text("\(old.origin) to \(old.destination), \(PATCOClock.accessibleTimeText(old.departure)). Reminder at \(PATCOClock.accessibleTimeText(old.fireDate)).")
                        } else {
                            Text("Set reminder?").font(.title2.bold())
                        }
                        PATCOSectionRule()
                        Text("\(plan.origin) to \(plan.destination), \(PATCOClock.accessibleTimeText(plan.departure))")
                            .font(.headline)
                        Stepper(value: $minutes, in: 0...15) {
                            Text(minutes == 0 ? plan.timingText : "\(minutes) min before \(plan.kind == .leave ? "leave-by time" : "scheduled departure")")
                        }
                        if plan.kind == .leave {
                            Text("Uses a fixed estimate that may be based on straight-line distance, not a route. It will not update automatically.").font(.footnote)
                        }
                        Text(plan.canSchedule(at: now) ? "Notify at \(PATCOClock.accessibleTimeText(plan.fireDate))" : "This reminder time has passed.")
                        Button(old == nil ? "Set reminder" : "Replace") { finish(plan) }
                            .buttonStyle(PATCOPrimaryButtonStyle())
                            .disabled(!plan.canSchedule(at: now))
                        Button(old == nil ? "Cancel" : "Keep", role: .cancel) { finish(nil) }
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .padding(24)
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func reminderDisclosure(at now: Date) -> some View {
        DisclosureGroup(isExpanded: $showsReminders) {
            LiveTimeline(interval: 30) { now in
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(DepartureReminderPlan.Kind.allCases, id: \.rawValue) { kind in
                        let active = reminders.active(kind, for: departure)
                        let leaveBy = catchStatusAt(now)?.leaveByDate
                        let proposed = DepartureReminderPlan(kind: kind,
                            selectionKey: DepartureReminderPlan.selectionKey(for: departure),
                            origin: departure.origin.name, destination: departure.destination.name,
                            departure: departure.departureDate, leaveBy: kind == .leave ? leaveBy : nil,
                            leadMinutes: reminders.preferredMinutes(kind))
                        let initialPlan = proposed.canSchedule(at: now) ? proposed : proposed.withLeadMinutes(0)
                        Toggle(isOn: Binding(get: { reminders.active(kind, for: departure) != nil }, set: { enabled in
                            if enabled {
                                reminders.clearFeedback()
                                pendingReminder = ReminderReview(proposed: initialPlan, existing: reminders.current(kind))
                            } else if let active {
                                reminders.cancel(active)
                            }
                        })) {
                            Text(kind == .leave ? "Time to leave" : "Scheduled departure")
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .tint(Color.patcoAccent)
                        .disabled(reminders.isSaving || (active == nil && (!initialPlan.canSchedule(at: now) || didCompleteTrip || departure.isRemovedBySpecialSchedule || (presentation.hasTripProgress && presentation.session?.completed == true))))
                        .accessibilityIdentifier("trip.reminder.\(kind.rawValue)")
                        if active == nil, !initialPlan.canSchedule(at: now) {
                            let mode = SharedReachabilityModeStore.savedMode(originId: departure.origin.id, at: now)
                            Text(kind == .leave && leaveBy == nil ? (mode?.stationTimeUnavailable ?? "Time to station unavailable") : "Reminder time has passed")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if let active {
                            Stepper(value: Binding(get: { active.minutesBefore }, set: { minutes in
                                reminders.save(active.withLeadMinutes(minutes), replacing: active)
                            }), in: 0...15) {
                                Text(active.timingText)
                                    .monospacedDigit()
                            }
                            .disabled(reminders.isSaving)
                            .accessibilityLabel(kind == .leave ? "Minutes before leave-by" : "Minutes before scheduled departure")
                            .accessibilityValue("\(active.minutesBefore) minutes")
                            .accessibilityIdentifier("trip.reminder.\(kind.rawValue).minutes")
                            Text("Reminder: \(PATCOClock.accessibleTimeText(active.fireDate, now: now))")
                                .font(.body)
                                .accessibilityLabel("Reminder at \(PATCOClock.accessibleTimeText(active.fireDate))")
                            if kind == .leave {
                                Text("Uses the original estimate, which may be based on straight-line distance. It won't update automatically.")
                                    .patcoMenuDescription()
                            }
                        }
                    }
                    if reminders.isSaving(for: departure) {
                        ProgressView("Setting reminder…").font(.subheadline).frame(minHeight: 44)
                    } else if let message = reminders.message(for: departure, at: now) {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 8)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label("Reminders", systemImage: "bell")
                    .accessibilityIdentifier("trip.reminders")
                if !showsReminders {
                    Text("When to leave and when the train departs")
                        .patcoMenuDescription()
                    ForEach(DepartureReminderPlan.Kind.allCases, id: \.self) { kind in
                        if let plan = reminders.active(kind, for: departure) {
                            let name = kind == .leave ? "Leave" : "Departure"
                            Text("\(name) reminder at \(PATCOClock.accessibleTimeText(plan.fireDate))")
                                .patcoMenuDescription()
                        }
                    }
                }
            }
        }
        .disclosureGroupStyle(PATCODisclosureStyle())
    }

    private var reminderControls: some View {
        let fireDates = DepartureReminderPlan.Kind.allCases.compactMap {
            reminders.active($0, for: departure)?.fireDate
        }
        let changes = ([Date(), departure.departureDate] + fireDates).sorted()
        return TimelineView(.explicit(changes)) { _ in
            let now = Date()
            if now < departure.departureDate || fireDates.contains(where: { $0 > now }) {
                reminderDisclosure(at: now)
                PATCOSectionRule()
            }
        }
        .onChange(of: DepartureReminderPlan.selectionKey(for: departure)) {
            pendingReminder = nil
            reminders.select(departure)
        }
        .onDisappear { reminders.dismiss(departure) }
    }

    private var tripSpeed: some View {
        LiveTimeline(interval: 1) { now in
            if !didCompleteTrip, presentation.isUnderway(at: now),
               TripSpeedPresentation.isDuringTrip(departure: departure.departureDate,
                   arrival: departure.arrivalDate, now: now),
               let location = locationProvider.currentLocation,
               let speed = TripSpeedPresentation.milesPerHour(location, now: now),
               let geometry = PATCOTrackGeometry.bundled,
               geometry.isNearTrack(location),
               TripSpeedPresentation.isBeyondOrigin(location, origin: departure.origin.location,
                   destination: departure.destination.location, geometry: geometry) {
                Label {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Estimated speed")
                            .font(.caption)
                        Text(TripSpeedPresentation.label(milesPerHour: speed))
                    }
                } icon: {
                    Image(systemName: "speedometer")
                }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.patcoAccent)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Estimated train speed: \(TripSpeedPresentation.label(milesPerHour: speed))")
                    .accessibilityIdentifier("trip.speed")
                    .modifier(TripSpeedMapStyle())
            }
        }
    }

    private var sharedTripText: String {
        let format = Date.FormatStyle(date: .abbreviated, time: .shortened,
                                      timeZone: PATCOClock.calendar.timeZone)
        return """
        PATCO: \(departure.origin.name) to \(departure.destination.name)
        Scheduled departure: \(departure.departureDate.formatted(format))
        Scheduled arrival: \(departure.arrivalDate.formatted(format))
        Times are local to PATCO.
        """
    }

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        if !departure.isRemovedBySpecialSchedule {
            ToolbarItem(placement: isNextTrainPreview ? .topBarTrailing : .topBarLeading) {
                ShareLink(item: sharedTripText) {
                    Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Share scheduled trip")
                .accessibilityIdentifier("trip.share")
            }.patcoFlatToolbar()
        }
        if !isNextTrainPreview {
            ToolbarItem(placement: .topBarTrailing) {
                PATCOCloseButton(label: "Close trip details", action: onClose)
                    .frame(minWidth: 44, minHeight: 44)
            }.patcoFlatToolbar()
        }
    }

    private func optionsStatus(tracking: Bool) -> String {
        var items: [String] = []
        if tracking { items.append("Tracking stops") }
        if isLiveActivityShowing { items.append("Lock Screen schedule") }
        for kind in DepartureReminderPlan.Kind.allCases {
            if let plan = reminders.active(kind, for: departure) {
                let name = kind == .leave ? "Leave" : "Departure"
                items.append("\(name) reminder at \(PATCOClock.accessibleTimeText(plan.fireDate))")
            }
        }
        return items.joined(separator: " · ")
    }

    private var liveActivityControls: some View {
        LiveTimeline(interval: 30) { now in
            let activeJourney = presentation.hasTripProgress && tripProgress.session?.isActive(at: now) == true
            let completed = didCompleteTrip || (presentation.hasTripProgress && tripProgress.session?.completed == true)
            if completed {
                Button(completionButtonTitle, action: onClose)
                    .buttonStyle(PATCOPrimaryButtonStyle())
            } else if presentation.canTrack(at: now) {
                TimelineView(.explicit([min(now, departure.departureDate), departure.departureDate])) { _ in
                    VStack(alignment: .leading, spacing: 0) {
                        let status = optionsStatus(tracking: activeJourney)
                        if !status.isEmpty {
                            Text(status).patcoMenuDescription().padding(.vertical, 6)
                        }
                        Toggle(isOn: Binding(get: { activeJourney }, set: { enabled in
                            pendingTrackingLayout = TrackingControlLayout(
                                frame: trackingControlLayout.frame, isActive: enabled)
                            if enabled {
                                bluetoothStationTest.requestPermissionForTracking()
                                Task { await startTracking() }
                            }
                            else { Task { await stopTracking() } }
                        })) {
                            Label("Track train station stops", systemImage: "location.fill")
                                .patcoMenuTitle()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(minHeight: 54)
                        .accessibilityIdentifier(activeJourney ? "trip.stop" : "trip.start")
                        .tint(Color.patcoAccent)
                        .id("trip.tracking.control")
                        .onGeometryChange(for: TrackingControlLayout.self) { geometry in
                            TrackingControlLayout(frame: geometry.frame(in: .named("trip.details.viewport")),
                                                  isActive: activeJourney)
                        } action: { layout in
                            trackingControlLayout = layout
                        }

                        PATCOSectionRule()

                        let startWindowClosed = !isLiveActivityShowing && Date() >= departure.departureDate
                        Toggle(isOn: Binding(get: { isLiveActivityShowing }, set: { enabled in
                            Task { await setLiveActivity(enabled) }
                        })) {
                            Label("Show schedule on Lock Screen", systemImage: "platter.filled.top.and.arrow.up.iphone")
                                .patcoMenuTitle()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(minHeight: 54)
                        .tint(Color.patcoAccent)
                        .accessibilityIdentifier("trip.lockScreen")
                        .disabled(startWindowClosed || lockScreenAvailabilityMessage != nil)

                        if startWindowClosed {
                            Text("This trip can only be added to the Lock Screen before its scheduled departure at \(presentation.departureTimeText).")
                                .patcoMenuDescription()
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.bottom, 8)
                        } else if let lockScreenAvailabilityMessage {
                            Text(lockScreenAvailabilityMessage)
                                .patcoMenuDescription()
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.bottom, 8)
                        }
                        if let liveActivityMessage, liveActivityMessage != lockScreenAvailabilityMessage {
                            Text(liveActivityMessage)
                                .patcoMenuDescription()
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                }
                .disabled(isChangingTracking || isCompletingTrip)
            }
        }
    }

    private var arrivalAction: some View {
        LiveTimeline(interval: 30) { now in
            if !isNextTrainPreview, !didCompleteTrip, presentation.hasTripProgress,
               tripProgress.session?.isActive(at: now) == true,
               presentation.canTrack(at: now), now >= departure.departureDate {
                if completionFailed {
                    Text("Couldn't save arrival. Check the selected route and try again.")
                        .patcoMenuDescription()
                }
                Button {
                    if isNearDestination { Task { await completeTrip() } }
                    else { showsArrivalConfirmation = true }
                } label: {
                    Label(isCompletingTrip ? "Completing trip..." : "Mark as arrived", systemImage: "checkmark.circle")
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.patcoWine)
                .accessibilityIdentifier("trip.arrive")
                .disabled(isChangingTracking || isCompletingTrip)
            }
        }
    }

    private var isNearDestination: Bool {
        guard let location = locationProvider.currentLocation,
              LocationGuidancePolicy.isUsable(location, maxAge: 15), location.horizontalAccuracy <= 50 else { return false }
        return location.distance(from: departure.destination.location) + location.horizontalAccuracy <= 150
    }

    @MainActor
    private func detailStops(for candidate: Departure) -> [TripDetailStop] {
        let store = PATCOScheduleStore()
        return candidate.trip.stopTimes
            .filter { $0.sequence >= candidate.originTime.sequence && $0.sequence <= candidate.destinationTime.sequence }
            .sorted { $0.sequence < $1.sequence }
            .compactMap { time in store.station(for: time.stopId).map { TripDetailStop(station: $0, stopTime: time) } }
    }

    @MainActor
    private func startTracking() async {
        guard !isChangingTracking, !isCompletingTrip else { return }
        isChangingTracking = true
        defer { isChangingTracking = false }
        liveActivityMessage = await TripTrackingController.start(departure: departure, stops: stops,
                                                               locationProvider: locationProvider, tripProgress: tripProgress)
        if liveActivityMessage != nil { pendingTrackingLayout = nil }
        refreshLiveActivityState()
    }

    @MainActor
    private func stopTracking(returnToDepartures: Bool = false) async {
        guard !isChangingTracking, !isCompletingTrip, presentation.hasTripProgress, let key = tripProgress.session?.key else { return }
        guard !returnToDepartures || presentation.hasDepartureMismatch(at: Date()) else { return }
        isChangingTracking = true
        defer { isChangingTracking = false }
        liveActivityMessage = await TripTrackingController.cancel(key: key, departure: departure,
                                                                locationProvider: locationProvider, tripProgress: tripProgress)
        if liveActivityMessage != nil { pendingTrackingLayout = nil }
        refreshLiveActivityState()
        if returnToDepartures && liveActivityMessage == nil { onReturnToDepartures() }
    }

    @MainActor
    private func completeTrip() async {
        guard !isChangingTracking, !isCompletingTrip else { return }
        completionFailed = false
        isCompletingTrip = true
        defer { isCompletingTrip = false }
        await onArrived()
        await tripProgress.synchronize()
        guard presentation.hasTripProgress, tripProgress.session?.completed == true else {
            completionFailed = true
            return
        }
        didCompleteTrip = true
        _ = await PATCOLiveActivityStarter.stop(departure: departure, tripProgress: tripProgress)
        refreshLiveActivityState()
    }

    @MainActor
    private var lockScreenAvailabilityMessage: String? {
        isLiveActivityShowing || liveActivitiesEnabled ? nil : "Live Activities are disabled in Settings."
    }

    @MainActor
    private func setLiveActivity(_ enabled: Bool) async {
        guard !isChangingTracking, !isCompletingTrip else { return }
        isChangingTracking = true
        defer { isChangingTracking = false }
        refreshLiveActivityState()
        guard enabled != isLiveActivityShowing else { return }

        let message: String
        if isLiveActivityShowing {
            message = await PATCOLiveActivityStarter.stop(departure: departure, tripProgress: tripProgress)
        } else {
            guard liveActivitiesEnabled, Date() < departure.departureDate else { return }
            message = await PATCOLiveActivityStarter.start(departure: departure, stops: stops, tripProgress: tripProgress)
        }

        refreshLiveActivityState()
        liveActivityMessage = Self.isSuccessfulLiveActivityMessage(message) ? nil : message
    }

    private static func isSuccessfulLiveActivityMessage(_ message: String) -> Bool {
        message == "Showing on Lock Screen." || message == "Removed from Lock Screen."
    }

    @MainActor
    private func refreshLiveActivityState() {
        liveActivitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        isLiveActivityShowing = PATCOLiveActivityStarter.isShowing(departure: departure)
    }

}
