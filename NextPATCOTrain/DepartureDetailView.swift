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
            TripProgressStore.shared.installArrivalPreview(departure: departure, stops: stops, anchorIndex: anchorIndex, now: now)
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
    let onClose: () -> Void
    let completionButtonTitle: String
    let onDepartureChanged: (Departure) -> Void
    let onArrived: () async -> Void
    let locationProvider: LocationProvider

    @State private var liveActivityMessage: String?
    @State private var reminders = DepartureReminders.shared
    @State private var pendingReminder: DepartureReminderPlan?
    @State private var showsReminders = false
    @State private var showsReminderConfirmation = false
    @State private var isLiveActivityShowing = false
    @State private var isCompletingTrip = false
    @State private var isChangingTracking = false
    @State private var showsArrivalConfirmation = false
    @State private var showsDepartureSelection = false
    @State private var alternativeDepartures: [Departure] = []
    @State private var loadingDepartures = false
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
         onDepartureChanged: @escaping (Departure) -> Void = { _ in },
         catchStatusAt: @escaping (Date) -> TrainCatchStatus?, onArrived: @escaping () async -> Void = {},
         completionButtonTitle: String = "Return to departures",
         onClose: @escaping () -> Void) {
        self.tripProgress = tripProgress
        self.departure = departure
        self.nextDeparture = nextDeparture
        self.nextCatchStatusAt = nextCatchStatusAt
        self.onNextArrived = onNextArrived
        self.isNextTrainPreview = isNextTrainPreview
        self.stops = stops
        self.lineStations = lineStations
        self.catchStatusAt = catchStatusAt
        self.onClose = onClose
        self.completionButtonTitle = completionButtonTitle
        self.onDepartureChanged = onDepartureChanged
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
        VStack(spacing: 0) {
            sheetHeader
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 12)
                .background(Color.patcoWine)
                .environment(\.colorScheme, .dark)

            GeometryReader { viewport in
                ScrollViewReader { scroll in
                    ScrollView {
                      LiveTimeline(interval: 30) { now in
                        let onBoard = !didCompleteTrip && presentation.isUnderway(at: now)
                        VStack(alignment: .leading, spacing: 18) {
                            TripJourneySummary(presentation: presentation, didCompleteTrip: didCompleteTrip,
                                               catchStatusAt: catchStatusAt,
                                               nextDeparture: nextDeparture,
                                               onViewNextDeparture: { showsNextTrain = true },
                                               onChangeDeparture: { showsDepartureSelection = true })
                            if onBoard { tripMap }
                            if onBoard && !dynamicTypeSize.isAccessibilitySize { tripStops }
                            VStack(alignment: .leading, spacing: 4) {
                                Divider()
                                liveActivityControls
                                Divider()
                                reminderControls
                                Divider()
                                TripFareSummary(departure: departure) { selectedStationInformation = $0 }
                                if !onBoard { Divider() }
                            }
                            if !onBoard { tripMap }
                            if !onBoard || dynamicTypeSize.isAccessibilitySize { tripStops }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 30)
                        .patcoBrandedPanel()
                        .padding(.vertical, 16)
                      }
                    }
                    #if DEBUG && targetEnvironment(simulator)
                    .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-arrivalStopsPreview") ? .bottom : .top)
                    #endif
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
        .presentationBackground(Color.patcoWine)
        .sheet(isPresented: $showsNextTrain) {
            if let nextDeparture {
                TripDetailView(departure: nextDeparture, stops: detailStops(for: nextDeparture), lineStations: lineStations,
                    locationProvider: locationProvider, tripProgress: tripProgress,
                    isNextTrainPreview: true, catchStatusAt: nextCatchStatusAt,
                    onArrived: onNextArrived) {
                        showsNextTrain = false
                    }
                    .presentationDetents([.large])
            }
        }
        .patcoDialog("End trip at \(departure.destination.name)?", isPresented: $showsArrivalConfirmation,
                     message: "Your location does not confirm arrival. This will end tracking and show return departures.",
                     confirm: "Mark as arrived", action: { Task { await completeTrip() } })
        .sheet(item: $selectedStationInformation) { destination in
            StationInformationSheet(destination: destination)
        }
        .patcoDialog("Set reminder?", isPresented: $showsReminderConfirmation,
                     message: pendingReminder.map { plan in
                         "Notify at \(PATCOClock.accessibleTimeText(plan.fireDate)). \(plan.timingText)\(plan.minutesBefore == 0 ? "." : plan.kind == .leave ? " your estimated leave-by time." : " the scheduled departure.")\(plan.kind == .leave ? " Uses the current estimate, not continuous traffic updates." : "")"
                     } ?? "", confirm: "Set reminder", onCancel: { pendingReminder = nil }, action: {
            if let plan = pendingReminder {
                pendingReminder = nil
                Task { await reminders.save(plan) }
            }
        })
        .sheet(isPresented: $showsDepartureSelection) {
            NavigationStack {
                List {
                    PATCOBrandedSection { departureChoices }
                }
                .patcoSheetSurface()
                .navigationTitle("Change Departure")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) {
                    PATCOCloseButton(label: "Close departure selection") { showsDepartureSelection = false }
                }.patcoFlatToolbar() }
                .task {
                    loadingDepartures = true
                    let origin = departure.origin
                    let destination = departure.destination
                    let stopNames = stops.map { $0.station.name }
                    let now = Date()
                    alternativeDepartures = await SharedStorageExecutor.run {
                        let store = PATCOScheduleStore()
                        return store.departures(from: origin, to: destination,
                            after: now.addingTimeInterval(-2 * 3600), limit: nil)
                            .filter { !$0.isRemovedBySpecialSchedule
                                && $0.departureDate <= now.addingTimeInterval(3600)
                                && !ScheduledTripExpiration.hasExpired(arrivalDate: $0.arrivalDate, now: now) }
                            .filter { candidate in
                                candidate.trip.stopTimes
                                    .filter { $0.sequence >= candidate.originTime.sequence && $0.sequence <= candidate.destinationTime.sequence }
                                    .sorted { $0.sequence < $1.sequence }
                                    .compactMap { store.station(for: $0.stopId)?.name } == stopNames
                            }
                    }.filter { $0.departureDate != departure.departureDate }
                    loadingDepartures = false
                }
            }
            .presentationBackground(Color.patcoWine)
        }
        .task {
            refreshLiveActivityState()
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-arrivalScreenPreview") { return }
            #endif
            if let location = locationProvider.currentLocation {
                Task { await tripProgress.record(location, stations: stops.map(\.station)) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: PATCOLiveActivityStarter.activityDidChangeNotification)) { _ in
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

    private var reminderControls: some View {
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
                            if enabled { pendingReminder = initialPlan; showsReminderConfirmation = true }
                            else { reminders.cancel(kind) }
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
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let active {
                            Stepper(value: Binding(get: { active.minutesBefore }, set: { minutes in
                                Task { await reminders.save(active.withLeadMinutes(minutes)) }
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
                                Text("Uses the estimated time to the station from when you set the reminder. It won't update automatically.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let message = reminders.message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 8)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text("Reminders")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.patcoCharcoal)
                if !showsReminders {
                    ForEach(DepartureReminderPlan.Kind.allCases, id: \.self) { kind in
                        if let plan = reminders.active(kind, for: departure) {
                            let name = kind == .leave ? "Leave" : "Departure"
                            Text("\(name) reminder at \(PATCOClock.accessibleTimeText(plan.fireDate))")
                                .font(.caption)
                                .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                        }
                    }
                }
            }
            .frame(minHeight: 44)
        }
    }

    private var tripSpeed: some View {
        LiveTimeline(interval: 1) { now in
            if !didCompleteTrip, presentation.hasTripProgress,
               presentation.session?.isActive(at: now) == true,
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

    @ViewBuilder private var departureChoices: some View {
        if loadingDepartures { ProgressView() }
        else if alternativeDepartures.isEmpty { Text("No other departures available.") }
        ForEach(alternativeDepartures) { candidate in
            Button {
                Task { await changeDeparture(to: candidate) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(PATCOClock.timeText(candidate.departureDate))
                        .font(.headline)
                    Text("Scheduled arrival \(PATCOClock.timeText(candidate.arrivalDate))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(isChangingTracking)
        }
        if let liveActivityMessage { Text(liveActivityMessage) }
    }

    private var sheetHeader: some View {
        ZStack {
            Text("Departure Details")
                .font(.title3.weight(.bold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, 54)
                .foregroundStyle(Color.patcoSurfaceText)
                .frame(maxWidth: .infinity)

            HStack {
                if !departure.isRemovedBySpecialSchedule {
                    ShareLink(item: sharedTripText) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 20, weight: .semibold))
                    }
                    .buttonStyle(PATCOToolbarButtonStyle())
                    .accessibilityLabel("Share scheduled trip")
                    .accessibilityIdentifier("trip.share")
                }
                Spacer()

                if isNextTrainPreview {
                    Button(action: onClose) { Image(systemName: "chevron.left") }
                        .buttonStyle(PATCOToolbarButtonStyle())
                        .accessibilityLabel("Back to original departure")
                } else {
                    PATCOCloseButton(label: "Close trip details", action: onClose)
                }
            }
        }
    }

    private var liveActivityControls: some View {
        LiveTimeline(interval: 30) { now in
            let activeJourney = presentation.hasTripProgress && tripProgress.session?.isActive(at: now) == true
            let completed = didCompleteTrip || (presentation.hasTripProgress && tripProgress.session?.completed == true)
            if completed {
                Button(completionButtonTitle, action: onClose)
                    .buttonStyle(PATCOPrimaryButtonStyle())
            } else if presentation.canTrack(at: now) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: Binding(get: { activeJourney }, set: { enabled in
                        pendingTrackingLayout = TrackingControlLayout(
                            frame: trackingControlLayout.frame, isActive: enabled)
                        if enabled {
                            bluetoothStationTest.requestPermissionForTracking()
                            Task { await startTracking() }
                        }
                        else { Task { await stopTracking() } }
                    })) {
                        Label("Track trip progress", systemImage: "location.fill")
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier(activeJourney ? "trip.stop" : "trip.start")
                    .tint(Color.patcoAccent)
                    .id("trip.tracking.control")
                    .onGeometryChange(for: TrackingControlLayout.self) { geometry in
                        TrackingControlLayout(frame: geometry.frame(in: .named("trip.details.viewport")),
                                              isActive: activeJourney)
                    } action: { layout in
                        trackingControlLayout = layout
                    }

                    Divider()
                        .padding(.vertical, 4)

                    Toggle(isOn: Binding(get: { isLiveActivityShowing }, set: { _ in
                        Task { await toggleLiveActivity() }
                    })) {
                        Label("Show departure on Lock Screen", systemImage: "platter.filled.top.and.arrow.up.iphone")
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .tint(Color.patcoAccent)
                    .accessibilityIdentifier("trip.lockScreen")
                    .disabled(!isLiveActivityShowing && !liveActivitiesEnabled)

                    if let liveActivityStatusMessage {
                        Text(liveActivityStatusMessage)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.patcoSurfaceText.opacity(0.66))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .disabled(isChangingTracking || isCompletingTrip)
            }
        }
    }

    private var arrivalAction: some View {
        LiveTimeline(interval: 30) { now in
            if !didCompleteTrip, presentation.hasTripProgress,
               tripProgress.session?.isActive(at: now) == true,
               presentation.canTrack(at: now), now >= departure.departureDate {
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

    private func changeDeparture(to candidate: Departure) async {
        guard !isChangingTracking else { return }
        isChangingTracking = true
        defer { isChangingTracking = false }
        let candidateStops = detailStops(for: candidate)
        liveActivityMessage = await TripTrackingController.start(departure: candidate, stops: candidateStops,
            locationProvider: locationProvider, tripProgress: tripProgress)
        if liveActivityMessage == nil {
            if PATCOLiveActivityStarter.isShowing(departure: departure) {
                _ = await PATCOLiveActivityStarter.stop(departure: departure, tripProgress: tripProgress)
                _ = await PATCOLiveActivityStarter.start(departure: candidate, stops: candidateStops,
                    tripProgress: tripProgress)
            }
            showsDepartureSelection = false
            onDepartureChanged(candidate)
            onClose()
        }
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
    private func stopTracking() async {
        guard !isChangingTracking, !isCompletingTrip, presentation.hasTripProgress, let key = tripProgress.session?.key else { return }
        isChangingTracking = true
        defer { isChangingTracking = false }
        liveActivityMessage = await TripTrackingController.cancel(key: key, departure: departure,
                                                                locationProvider: locationProvider, tripProgress: tripProgress)
        if liveActivityMessage != nil { pendingTrackingLayout = nil }
        refreshLiveActivityState()
    }

    @MainActor
    private func completeTrip() async {
        guard !isChangingTracking, !isCompletingTrip else { return }
        isCompletingTrip = true
        defer { isCompletingTrip = false }
        await onArrived()
        await tripProgress.synchronize()
        guard presentation.hasTripProgress, tripProgress.session?.completed == true else {
            liveActivityMessage = "Unable to complete this trip. Check the selected route and try again."
            return
        }
        didCompleteTrip = true
        _ = await PATCOLiveActivityStarter.stop(departure: departure, tripProgress: tripProgress)
        refreshLiveActivityState()
    }

    @MainActor
    private var liveActivityStatusMessage: String? {
        liveActivityMessage ?? (liveActivitiesEnabled ? nil : "Live Activities are disabled in Settings.")
    }

    @MainActor
    private func toggleLiveActivity() async {
        guard !isChangingTracking, !isCompletingTrip else { return }
        isChangingTracking = true
        defer { isChangingTracking = false }
        refreshLiveActivityState()

        let message: String
        if isLiveActivityShowing {
            message = await PATCOLiveActivityStarter.stop(departure: departure, tripProgress: tripProgress)
        } else {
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
