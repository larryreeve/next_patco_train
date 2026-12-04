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
        let anchorIndex = max(1, times.count - 4)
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
    let stops: [TripDetailStop]
    let catchStatusAt: (Date) -> TrainCatchStatus?
    let onClose: () -> Void
    let onArrived: () async -> Void
    let locationProvider: LocationProvider

    @State private var liveActivityMessage: String?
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

    init(departure: Departure, stops: [TripDetailStop], locationProvider: LocationProvider,
         tripProgress: TripProgressStore = .shared,
         catchStatusAt: @escaping (Date) -> TrainCatchStatus?, onArrived: @escaping () async -> Void = {},
         onClose: @escaping () -> Void) {
        self.tripProgress = tripProgress
        self.departure = departure
        self.stops = stops
        self.catchStatusAt = catchStatusAt
        self.onClose = onClose
        self.onArrived = onArrived
        self.locationProvider = locationProvider
    }

    private var presentation: TripDetailPresentation {
        TripDetailPresentation(departure: departure, stops: stops, session: tripProgress.session,
            tripKey: tripProgress.tripKey, progress: tripProgress.progress)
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
                .background(Color(uiColor: .systemGroupedBackground))

            GeometryReader { viewport in
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            TripJourneySummary(presentation: presentation, didCompleteTrip: didCompleteTrip,
                                               catchStatusAt: catchStatusAt,
                                               onChangeDeparture: { showsDepartureSelection = true })
                            liveActivityControls
                            TripRouteMap(presentation: presentation, location: locationProvider.currentLocation,
                                         bluetoothDetectedStations: bluetoothDetectedStations) {
                                tripSpeed
                            }
                            TripStopTimeline(presentation: presentation,
                                             bluetoothDetectedStations: bluetoothDetectedStations,
                                             onOpenStationInformation: { selectedStationInformation = $0 }) {
                                arrivalAction
                            }
                            TripFareSummary(departure: departure) { selectedStationInformation = $0 }
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, 6)
                        .padding(.bottom, 30)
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
        .background(Color(uiColor: .systemGroupedBackground))
        .confirmationDialog("End trip at \(departure.destination.name)?", isPresented: $showsArrivalConfirmation, titleVisibility: .visible) {
            Button("Mark as arrived") { Task { await completeTrip() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your location does not confirm arrival. This will end tracking and show return departures.")
        }
        .sheet(item: $selectedStationInformation) { destination in
            StationInformationSheet(destination: destination)
        }
        .sheet(isPresented: $showsDepartureSelection) {
            NavigationStack {
                List {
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
                .navigationTitle("Change Departure")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showsDepartureSelection = false }
                } }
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
            }
        }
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
                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.patcoSurfaceText)
                        .frame(width: 46, height: 46)
                        .background(Color.patcoRow.opacity(0.88), in: Circle())
                }
                .accessibilityLabel("Close trip details")
            }
        }
    }

    private var liveActivityControls: some View {
        LiveTimeline(interval: 30) { now in
            let activeJourney = presentation.hasTripProgress && tripProgress.session?.isActive(at: now) == true
            let completed = didCompleteTrip || (presentation.hasTripProgress && tripProgress.session?.completed == true)
            if completed {
                Button("Return to departures", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 8))
                    .tint(Color.patcoAccent)
            } else if presentation.canTrack(at: now) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: Binding(get: { activeJourney }, set: { enabled in
                        pendingTrackingLayout = TrackingControlLayout(
                            frame: trackingControlLayout.frame, isActive: enabled)
                        if enabled { Task { await startTracking() } }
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

                    Text("Tracks your progress while you're riding the train.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if BluetoothReleaseAvailability.isEnabled && activeJourney {
                        Text(bluetoothStationTest.status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("trip.bluetoothStatus")
                    }

                    Toggle(isOn: Binding(get: { isLiveActivityShowing }, set: { _ in
                        Task { await toggleLiveActivity() }
                    })) {
                        Label("Show on Lock Screen", systemImage: "platter.filled.top.and.arrow.up.iphone")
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
                .overlay(alignment: .top) { if activeJourney { Divider() } }
                .overlay(alignment: .bottom) { if activeJourney { Divider() } }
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
    private func changeDeparture(to candidate: Departure) async {
        guard !isChangingTracking else { return }
        isChangingTracking = true
        defer { isChangingTracking = false }
        let store = PATCOScheduleStore()
        let candidateStops = candidate.trip.stopTimes
            .filter { $0.sequence >= candidate.originTime.sequence && $0.sequence <= candidate.destinationTime.sequence }
            .sorted { $0.sequence < $1.sequence }
            .compactMap { time in store.station(for: time.stopId).map { TripDetailStop(station: $0, stopTime: time) } }
        liveActivityMessage = await TripTrackingController.start(departure: candidate, stops: candidateStops,
            locationProvider: locationProvider, tripProgress: tripProgress)
        if liveActivityMessage == nil {
            if PATCOLiveActivityStarter.isShowing(departure: departure) {
                _ = await PATCOLiveActivityStarter.stop(departure: departure, tripProgress: tripProgress)
                _ = await PATCOLiveActivityStarter.start(departure: candidate, stops: candidateStops,
                    tripProgress: tripProgress)
            }
            showsDepartureSelection = false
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
