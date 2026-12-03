import ActivityKit
import CoreLocation
import MapKit
import Observation
import SwiftUI
import UIKit
import WidgetKit

#if DEBUG && targetEnvironment(simulator)
/// Uses production views with isolated sample preferences for marketing captures.
struct StoreScreenshotScreen: View {
    @State private var model = HomeScreenModel.storeScreenshotModel()
    @StateObject private var policy = UpgradePolicyController()

    var body: some View {
        HomeScreenContent(model: model)
            .environmentObject(policy)
            .task {
                model.route.selectRoute(originId: "2", destinationId: "14")
            }
    }
}

private final class StoreScreenshotLocationManager: LocationManaging {
    weak var delegate: CLLocationManagerDelegate?
    var authorizationStatus: CLAuthorizationStatus = .authorizedWhenInUse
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

extension HomeScreenModel {
    static func storeScreenshotModel() -> HomeScreenModel {
        let defaults = UserDefaults(suiteName: "patco.store-screenshot-samples")!
        defaults.removePersistentDomain(forName: "patco.store-screenshot-samples")
        let saved = SavedRouteStore(defaults: defaults)
        saved.save(name: "Work", originId: "2", destinationId: "14")
        saved.save(name: "Home", originId: "14", destinationId: "2")
        let provider = LocationProvider(manager: StoreScreenshotLocationManager())
        let source = CLLocation(coordinate: .init(latitude: 39.852, longitude: -75.020),
            altitude: 0, horizontalAccuracy: 10, verticalAccuracy: 1, timestamp: Date())
        provider.receivedLocations([source])
        let model = HomeScreenModel(defaults: defaults, savedRouteStore: saved, locationProvider: provider)
        model.reachabilityLocation = source
        model.travelEstimates.driveTimeEstimate = TravelTimeEstimate(originId: "2", sourceLocation: source,
            minutes: 8, fetchedAt: Date(), routeDistanceMeters: 4200)
        model.travelEstimates.walkingTimeEstimate = TravelTimeEstimate(originId: "2", sourceLocation: source,
            minutes: 42, fetchedAt: Date(), routeDistanceMeters: 3200)
        if let origin = model.schedule.store.station(for: "2") {
            let cacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("store-screenshot-travel")
            SharedTravelTimeEstimateCache.save(mode: .driving, origin: origin, currentLocation: source,
                minutes: 8, routeDistanceMeters: 4200, directory: cacheDirectory)
            SharedTravelTimeEstimateCache.save(mode: .walking, origin: origin, currentLocation: source,
                minutes: 42, routeDistanceMeters: 3200, directory: cacheDirectory)
        }
        // The simulator capture represents a successfully checked sample schedule.
        let dates = SpecialScheduleSnapshot.window(Date())
        let cached = SharedSpecialScheduleCache.snapshot().schedules(for: dates)
        let storage = SharedSpecialScheduleCache.storage
        if let request = try? storage.begin(dates: dates, now: Date(), interval: 0, force: true) {
            try? storage.complete(request, batch: .init(schedules: cached, completedDates: dates), now: Date())
        }
        SharedReachabilityModeStore.save(mode: .driving, originId: "2")
        return model
    }
}
#endif

/// Coordinates the home screen; presentation is kept in the Home* views.
@MainActor @Observable
final class HomeScreenModel {
    var liveTripRevision = 0
    let tripProgress: TripProgressStore
    let savedRouteStore: SavedRouteStore

    let locationProvider: LocationProvider
    let alertProvider: PATCOAlertProvider

    var isShowingScheduleDatePicker = false
    var departures: [Departure] = []
    var sharedTrip: SharedTripState.Snapshot?
    @ObservationIgnored private var sharedTripRequest = UUID()
    var isFindingNearestStation = false
    let routePreferences: RoutePreferences
    var selectedDeparture: Departure?
    var inAppBrowserURL: BrowserURL?
    var showsEarlierDepartures = false
    let refreshCoordinator: AppRefreshCoordinator
    var isRefreshing: Bool { refreshCoordinator.isRefreshing }
    #if DEBUG
    var isShowingAbout = ProcessInfo.processInfo.arguments.contains("-showInformation")
    #else
    var isShowingAbout = false
    #endif
    var isShowingLocationPermissionExplanation = false
    let travelEstimates: TravelEstimateController
    var reachabilityLocation: CLLocation?
    var lastReachabilityLocationUpdate: Date?
    var lastWidgetReachabilityReloadAt: Date?
    let widgetReloads: WidgetReloadCoordinator
    var pendingDepartureDeepLink: DepartureDeepLink?

    let reachabilityLocationMinInterval: TimeInterval = 30
    let reachabilityLocationMinDistance: CLLocationDistance = 250
    let widgetReachabilityReloadInterval: TimeInterval = 2 * 60
    let hidesPromotionalDates = ProcessInfo.processInfo.arguments.contains("-promotionalScreenshots")

    @ObservationIgnored private let defaults: UserDefaults
    var scenePhase: ScenePhase = .inactive
    var hasSeenLocationPermissionExplanation: Bool {
        get { defaults.bool(forKey: "hasSeenLocationPermissionExplanation") }
        set { defaults.set(newValue, forKey: "hasSeenLocationPermissionExplanation") }
    }

    init(schedule: HomeScheduleController = HomeScheduleController(),
         routePreferences: RoutePreferences = .live, defaults: UserDefaults = .standard,
         savedRouteStore: SavedRouteStore = SavedRouteStore(),
         tripProgress: TripProgressStore = .shared,
         locationProvider: LocationProvider = LocationProvider(),
         alertProvider: PATCOAlertProvider = PATCOAlertProvider(),
         refreshCoordinator: AppRefreshCoordinator = AppRefreshCoordinator(),
         travelEstimates: TravelEstimateController = TravelEstimateController(),
         widgetReloads: WidgetReloadCoordinator = WidgetReloadCoordinator()) {
        self.tripProgress = tripProgress
        self.savedRouteStore = savedRouteStore
        self.locationProvider = locationProvider
        self.alertProvider = alertProvider
        self.refreshCoordinator = refreshCoordinator
        self.travelEstimates = travelEstimates
        self.widgetReloads = widgetReloads
        self.schedule = schedule
        self.routePreferences = routePreferences
        self.defaults = defaults

    }

    let schedule: HomeScheduleController
    func applyCachedSpecialSchedules() {
        schedule.applyCachedSpecialSchedules()
        LastTrainReminder.shared.reconcile(with: schedule.store)
    }
    func scheduleUpdated(_ defaultsChanged: Bool) {
        if defaultsChanged { route.applyDefaultsIfNeeded() } else { refreshDepartures() }
    }
    func forceGTFSUpdate(progress: @escaping @MainActor (PATCOGTFSUpdateService.UpdateStage) -> Void) async -> String {
        await schedule.forceGTFSUpdate(progress: progress, onUpdated: scheduleUpdated,
            onReload: { [weak self] in self?.requestWidgetReload(reason: $0, force: true) })
    }
    func refreshScheduleFeed() async {
        await schedule.refreshScheduleFeed(onUpdated: scheduleUpdated,
            onReload: { [weak self] in self?.requestWidgetReload(reason: $0, force: true) })
    }
    func checkFutureSpecialSchedule(for date: Date) async {
        await schedule.checkFutureSpecialSchedule(for: date, onUpdated: refreshDepartures)
    }

    @ObservationIgnored lazy var route = HomeRouteController(
        schedule: schedule, locationProvider: locationProvider,
        savedRouteStore: savedRouteStore, routePreferences: routePreferences, tripProgress: tripProgress,
        refreshDepartures: { [weak self] in self?.refreshDepartures() },
        reloadWidgets: { [weak self] in self?.requestWidgetReload(reason: $0, force: $1) },
        displayedDepartures: { [weak self] in self?.departures ?? [] },
        isActive: { [weak self] in self?.scenePhase == .active })

    @ObservationIgnored private lazy var journeyLocations = JourneyLocationWorkflow(
        progress: tripProgress, locationProvider: locationProvider, store: schedule.store,
        endActivities: { [tripProgress] name in Task { await PATCOLiveActivityStarter.endActivities(arrivingAt: name, tripProgress: tripProgress) } },
        reloadWidgets: { [weak self] in self?.requestWidgetReload(reason: $0, force: true) })

    var reachability: HomeReachabilityPresentation {
        .init(isViewingToday: schedule.isViewingToday, departures: departures, sharedTrip: sharedTrip,
              authorizationStatus: locationProvider.authorizationStatus, reachabilityLocation: reachabilityLocation,
              isUsingTemporaryStationRoute: route.isUsingTemporaryStationRoute,
              drivingEstimateInFlight: travelEstimates.drivingEstimateInFlight,
              driveTimeEstimate: travelEstimates.driveTimeEstimate, walkingTimeEstimate: travelEstimates.walkingTimeEstimate)
    }
    var visibleAlerts: [VisibleAlert] {
        alertProvider.alerts.compactMap(VisibleAlert.init)
    }

    var isRefreshInProgress: Bool {
        isRefreshing || alertProvider.isLoading || schedule.specialSchedules.isLoading
    }

    func prepareLocationAccess() {
        DestinationRegionMonitor.shared.start(requestAuthorization: true)
        switch locationProvider.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            hasSeenLocationPermissionExplanation = true
            startLocationUpdatesIfAuthorized()
        case .notDetermined:
            isShowingLocationPermissionExplanation = !hasSeenLocationPermissionExplanation
        case .denied, .restricted:
            hasSeenLocationPermissionExplanation = true
        @unknown default:
            break
        }
    }

    func startLocationUpdatesIfAuthorized() {
        locationProvider.refreshForForeground()
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        scenePhase = phase
        locationProvider.isInBackground = phase != .active
        if phase == .active {
            // Reopening the app at the return origin is a new opportunity to track a trip.
            route.resetArrivalSuppression()
            startLocationUpdatesIfAuthorized()
            refreshForForeground()
            route.publishAppRoute()
            requestWidgetReload(reason: "App route takes priority", force: true)
        } else {
            if phase == .background { refreshCoordinator.enteredBackground() }
            locationProvider.stopUpdatingLocation()
            route.publishAppRoute()
        }
    }

    func requestLocationAccess() {
        locationProvider.startUpdatingLocation()
    }

    func requestWidgetReload(reason: String, force: Bool = false) {
        guard scenePhase == .active || force else { return }
        widgetReloads.requestAsync(reason: reason, force: force, isActive: { [weak self] in self?.scenePhase == .active }) { [weak self] now in
            guard let self else { return }
            // Publish a matching snapshot before asking another process to render this revision.
            if let revision = route.sharedRouteRevision {
                _ = await SharedTripState.prepare(routeRevision: revision,
                    location: locationProvider.currentLocation,
                    locationAllowed: LocationInteractionPolicy.isAuthorized(locationProvider.authorizationStatus),
                    now: now)
            }
        }
    }

    func refreshForForeground(force: Bool = false) {
        guard scenePhase == .active else { return }
        let shouldRefresh = refreshCoordinator.beginForegroundRefresh()
        guard force || shouldRefresh else { return }
        SharedWidgetDiagnostics.record("App foregrounded", detail: "Refreshing app data")
        Task {
            await PATCOLiveActivityStarter.endExpiredActivities(tripProgress: tripProgress)
            await refreshAll()
        }
    }

    @MainActor
    func findNearestStation() async {
        guard !isFindingNearestStation, schedule.isViewingToday else { return }
        route.publishAppRoute()
        guard let previous = await SharedStorageExecutor.run({ SharedRouteCoordinator.current() }) else { return }
        isFindingNearestStation = true
        route.nearestStationMessage = nil
        defer { isFindingNearestStation = false }
        let requestedAt = Date()
        locationProvider.requestLocation()
        var request = NearestStationSelectionRequest(expectedRevision: previous.revision, requestedAt: requestedAt)
        while true {
            let pending = request
            let location = locationProvider.currentLocation
            let authorization = locationProvider.authorizationStatus
            let foreground = scenePhase == .active
            let today = schedule.isViewingToday
            let cancelled = Task.isCancelled
            let stations = schedule.store.stations
            let result = await SharedStorageExecutor.run {
                var next = pending
                let outcome = next.poll(location: location, authorization: authorization,
                    isForeground: foreground, isViewingToday: today, cancelled: cancelled, stations: stations)
                return (next, outcome)
            }
            request = result.0
            let outcome = result.1
            switch outcome {
            case .waiting:
                break
            case .cancelled:
                return
            case .denied, .timedOut, .routeChanged, .staleLocation, .inaccurateLocation,
                 .ambiguousStation, .invalidLocation, .stationsUnavailable:
                route.nearestStationMessage = outcome.failureMessage
                SharedWidgetDiagnostics.record("Nearest station selection failed", detail: outcome.failureMessage ?? "Unknown reason")
                return
            case .selected(let selected):
                if let location = locationProvider.currentLocation {
                    SharedWidgetDiagnostics.record("Nearest station selected", detail:
                        "\(request.usedRecentLocationFallback ? "Recent reading fallback" : "Fresh reading"); "
                        + "age \(Int(Date().timeIntervalSince(location.timestamp))) sec; accuracy \(Int(location.horizontalAccuracy)) m")
                }
                routePreferences.clearJourneyDirection()
                routePreferences.clearManualStationSelection()
                route.publishAppRoute()
                route.resetArrivalSuppression()
                route.nearestRouteStationName = route.selectedStation(selected.originId)?.name
                updateReachabilityLocationIfNeeded(locationProvider.currentLocation, force: true)
                refreshDepartures()
                requestWidgetReload(reason: "Nearest station selected", force: true)
                return
            }
            do { try await Task.sleep(nanoseconds: 200_000_000) }
            catch { return }
        }
    }

    func performReachabilityLocationAction() {
        switch locationProvider.authorizationStatus {
        case .denied, .restricted:
            guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else { return }
            UIApplication.shared.open(settingsURL)
        case .notDetermined:
            requestLocationAccess()
        default:
            locationProvider.requestLocation()
        }
    }

    func locationFreshnessText(for timestamp: Date) -> String {
        let minutes = max(1, Int(Date().timeIntervalSince(timestamp) / 60))
        return minutes == 1 ? "Location updated 1 min ago" : "Location updated \(minutes) mins ago"
    }

    var routeSummary: String {
        guard let origin = route.selectedStation(route.originId), let destination = route.selectedStation(route.destinationId) else {
            return "Lindenwold to 15/16th and Locust"
        }

        return "\(origin.name) to \(destination.name)"
    }

    var routeDetailSummary: String? {
        guard let departure = departures.first(where: { !$0.isRemovedBySpecialSchedule }) else { return nil }

        return "\(departure.directionLabel) • \(departure.travelMinutes) min ride"
    }

    func updateReachabilityLocationIfNeeded(_ location: CLLocation?, force: Bool = false) {
        guard let location, LocationGuidancePolicy.isUsable(location) else {
            if let previousLocation = reachabilityLocation,
               LocationGuidancePolicy.isUsable(previousLocation) {
                return
            }
            reachabilityLocation = nil
            lastReachabilityLocationUpdate = nil
            travelEstimates.driveTimeEstimate = nil
            travelEstimates.walkingTimeEstimate = nil
            refreshDepartures()
            return
        }

        let now = Date()
        let shouldUpdate: Bool
        if force || reachabilityLocation == nil || lastReachabilityLocationUpdate == nil {
            shouldUpdate = true
        } else if let reachabilityLocation,
                  location.distance(from: reachabilityLocation) >= reachabilityLocationMinDistance {
            shouldUpdate = true
        } else if let lastReachabilityLocationUpdate,
                  now.timeIntervalSince(lastReachabilityLocationUpdate) >= reachabilityLocationMinInterval {
            shouldUpdate = true
        } else {
            shouldUpdate = false
        }

        guard shouldUpdate else {
            // Fresh stationary fixes should renew freshness without recalculating travel estimates.
            if let previousLocation = reachabilityLocation,
               location.timestamp > previousLocation.timestamp {
                reachabilityLocation = location
            }
            return
        }

        reachabilityLocation = location
        lastReachabilityLocationUpdate = now
        if let origin = route.selectedStation(route.originId),
           LocationGuidancePolicy.isAtStation(location, station: origin.location),
           SharedReachabilityModeStore.clearOnArrival(originId: origin.id) {
            requestWidgetReload(reason: "Arrived at station", force: true)
            lastWidgetReachabilityReloadAt = now
        } else if lastWidgetReachabilityReloadAt.map({
            now.timeIntervalSince($0) >= widgetReachabilityReloadInterval
        }) ?? true {
            requestWidgetReload(reason: "Location changed")
            lastWidgetReachabilityReloadAt = now
        }
        refreshDepartures()
    }

    private let locationActions = MainActorSerialActions()

    func handleLocationUpdate(_ location: CLLocation?) {
        let revision = route.sharedRouteRevision
        locationActions.submit { await self.handleLocationUpdateNow(location, expectedRevision: revision) }
    }

    private func handleLocationUpdateNow(_ location: CLLocation?, expectedRevision: Int?) async {
        guard await journeyLocations.receive(location, isViewingToday: schedule.isViewingToday,
                                       displayedRevision: route.sharedRouteRevision) else { return }
        if let location {
            let destination = route.selectedStation(route.destinationId)
            let nearestStation = schedule.store.nearestStation(to: location)
            let detectedStation = route.stationAtCurrentLocation(location)
            let speed = location.speed.isFinite && location.speed >= 0
                ? "\(LocationDiagnosticFormatting.speedInMPH(location.speed)) (\(location.speed.formatted(.number.precision(.fractionLength(1)))) m/sec)" : "unavailable"
            let nearestDistance = nearestStation.map { "\(Int(location.distance(from: $0.location).rounded())) m" } ?? "unknown"
            let distance = destination.map { "\(Int(location.distance(from: $0.location).rounded())) m" } ?? "unknown"
            ArrivalDiagnostics.record("Location reading", detail: "Age \(Int(Date().timeIntervalSince(location.timestamp))) sec; accuracy \(Int(location.horizontalAccuracy)) m; speed \(speed); nearest station \(nearestStation?.name ?? "unknown") (\(nearestDistance)); nearby station candidate \(detectedStation?.name ?? "none"); origin \(route.selectedStation(route.originId)?.name ?? "none"); destination \(destination?.name ?? "none"); destination distance \(distance); \(LocationDiagnosticFormatting.eligibility(location)); inside destination boundary \(destination.map { LocationGuidancePolicy.isAtStation(location, station: $0.location) } ?? false)",
                context: .init(component: "app.location", journeyID: tripProgress.session?.key,
                    routeRevision: route.sharedRouteRevision, observationTimestamp: location.timestamp,
                    decision: .observed))
        }
        if let location, LocationGuidancePolicy.isUsable(location) {
            SharedCurrentLocationCache.save(location)
        }

        let detectedStationId = location.flatMap { route.stationAtCurrentLocation($0)?.id }
        let crossedStationBoundary = detectedStationId != route.currentStationId

        var transaction = Transaction()
        transaction.disablesAnimations = crossedStationBoundary
        withTransaction(transaction) {
            route.applyNearestStation(location, expectedRevision: expectedRevision)
            if scenePhase == .active {
                updateReachabilityLocationIfNeeded(location, force: crossedStationBoundary)
            }
        }
    }

    func openDirections(to station: Station, mode: StationTravelMode) {
        let destination = MKMapItem(placemark: MKPlacemark(coordinate: station.coordinate))
        destination.name = "\(station.name) PATCO Station"
        destination.openInMaps(launchOptions: [
            MKLaunchOptionsDirectionsModeKey: mode.mapsDirectionsMode
        ])
    }

    func setReachabilityMode(_ mode: StationTravelMode) {
        guard let origin = route.selectedStation(route.originId) else { return }

        showsEarlierDepartures = false
        SharedReachabilityModeStore.save(mode: mode.sharedMode, originId: origin.id)
        refreshReachabilityModeSelection()
    }

    func refreshReachabilityModeSelection() {
        showsEarlierDepartures = false
        refreshDepartures()
        requestWidgetReload(reason: "Reachability mode changed", force: true)
        if let origin = route.selectedStation(route.originId) {
            Task { await refreshTravelTimeEstimatesIfNeeded(origin: origin) }
        }
    }

    func tripStops(for departure: Departure) -> [TripDetailStop] {
        departure.trip.stopTimes
            .filter { $0.sequence >= departure.originTime.sequence && $0.sequence <= departure.destinationTime.sequence }
            .sorted { $0.sequence < $1.sequence }
            .compactMap { stopTime in
                schedule.store.station(for: stopTime.stopId).map {
                    TripDetailStop(station: $0, stopTime: stopTime)
                }
            }
    }

    func refreshDepartures() {
        route.publishAppRoute()
        guard let origin = route.selectedStation(route.originId), let destination = route.selectedStation(route.destinationId), origin != destination else {
            departures = []
            return
        }

        let now = Date()
        if !schedule.isViewingToday {
            sharedTrip = nil
            let selectedDay = schedule.patcoCalendar.startOfDay(for: schedule.selectedScheduleDate)
            departures = schedule.store.departures(
                from: origin,
                to: destination,
                after: selectedDay,
                limit: nil
            )
                .filter { schedule.patcoCalendar.isDate($0.departureDate, inSameDayAs: selectedDay) }
            resolvePendingDepartureDeepLink()
            return
        }

        let permission = locationProvider.authorizationStatus
        let request = UUID()
        sharedTripRequest = request
        let revision = route.sharedRouteRevision
        let location = reachabilityLocation ?? locationProvider.currentLocation ?? SharedCurrentLocationCache.location()
        Task { [weak self] in
            guard let revision else { return }
            let update = await SharedTripState.prepare(routeRevision: revision, location: location,
                locationAllowed: LocationInteractionPolicy.isAuthorized(permission), now: now)
            let snapshot: SharedTripState.Snapshot?
            if let update { snapshot = update.snapshot }
            else { snapshot = await SharedTripState.currentAsync() }
            guard let self, sharedTripRequest == request, schedule.isViewingToday,
                  route.sharedRouteRevision == revision, snapshot?.routeRevision == revision else { return }
            if let snapshot { adoptSharedTrip(snapshot) }
            if update?.shouldReloadWidgets == true { requestWidgetReload(reason: "Shared trip state updated") }
        }
        // Widget snapshots exclude past trains; query the app's grace window
        // directly so recently departed trains also survive refreshes.
        let upcomingDepartures = schedule.store.departures(
            from: origin,
            to: destination,
            after: EarlierDeparturesPolicy.earliestDeparture(at: now),
            limit: nil
        )
        let todayDepartures = upcomingDepartures.filter {
            $0.departureDate < now || schedule.patcoCalendar.isDate($0.departureDate, inSameDayAs: now)
        }

        if todayDepartures.count >= 3 {
            departures = todayDepartures
        } else {
            let nextDayDepartures = upcomingDepartures
                .filter { $0.departureDate >= now && !schedule.patcoCalendar.isDate($0.departureDate, inSameDayAs: now) }
                .prefix(3 - todayDepartures.count)
            departures = todayDepartures + nextDayDepartures
        }

        Task {
            await refreshTravelTimeEstimatesIfNeeded(origin: origin)
        }

        resolvePendingDepartureDeepLink()
    }

    func handleDeepLink(_ url: URL) {
        if url.host == "widget" {
            refreshForForeground(force: true)
            return
        }

        guard let deepLink = DepartureDeepLink(url: url) else {
            return
        }

        pendingDepartureDeepLink = deepLink
        resolvePendingDepartureDeepLink()
    }

    func resolvePendingDepartureDeepLink() {
        guard let deepLink = pendingDepartureDeepLink else {
            return
        }

        guard let departure = schedule.store.departure(matching: deepLink) else {
            return
        }

        selectedDeparture = departure
        pendingDepartureDeepLink = nil
    }

    @MainActor
    func refreshTravelTimeEstimatesIfNeeded(origin: Station) async {
        await travelEstimateActions.run {
            await self.refreshTravelTimeEstimatesNow(origin: origin)
        }
    }

    private let travelEstimateActions = MainActorSerialActions()

    @MainActor
    private func refreshTravelTimeEstimatesNow(origin: Station) async {
        guard scenePhase == .active, schedule.isViewingToday, route.originId == origin.id,
              let startingRevision = route.sharedRouteRevision else { return }
        // Resolve station exit and the restored route before choosing which Maps
        // request to make. The previous snapshot may still say "At station".
        let context = travelEstimateContext
        guard let prepared = await SharedTripState.prepare(routeRevision: startingRevision,
            location: context.location, locationAllowed: LocationInteractionPolicy.isAuthorized(context.authorization)),
            scenePhase == .active, schedule.isViewingToday, route.originId == origin.id,
            route.sharedRouteRevision == startingRevision else { return }
        adoptSharedTrip(prepared.snapshot)
        if reachability.isAtDepartureStation || reachability.currentReachabilityMode == .driving {
            await refreshDriveTimeEstimate(origin: origin, force: false)
        } else {
            await refreshWalkingTimeEstimate(origin: origin, force: false)
        }
        guard scenePhase == .active, schedule.isViewingToday, route.originId == origin.id, let revision = route.sharedRouteRevision else { return }
        let permission = locationProvider.authorizationStatus
        if let update = await SharedTripState.prepare(routeRevision: revision,
                                  location: reachabilityLocation ?? locationProvider.currentLocation,
                                  locationAllowed: permission == .authorizedAlways || permission == .authorizedWhenInUse),
           route.sharedRouteRevision == revision, schedule.isViewingToday {
            adoptSharedTrip(update.snapshot)
            if update.shouldReloadWidgets { requestWidgetReload(reason: "Shared travel guidance updated") }
        }
    }

    @MainActor
    var travelEstimateContext: TravelEstimateController.Context {
        let latestLocation = [locationProvider.currentLocation, reachabilityLocation, reachability.usableReachabilityLocation]
            .compactMap { $0 }.filter { LocationGuidancePolicy.isUsable($0, maxAge: 180) }
            .max { $0.timestamp < $1.timestamp }
        return .init(isActive: scenePhase == .active, isViewingToday: schedule.isViewingToday, originId: route.originId,
              routeRevision: route.sharedRouteRevision, location: latestLocation,
              authorization: locationProvider.authorizationStatus)
    }

    private func adoptSharedTrip(_ snapshot: SharedTripState.Snapshot) {
        guard snapshot.routeRevision == route.sharedRouteRevision else { return }
        if let current = sharedTrip, current.routeRevision == snapshot.routeRevision,
           current.preparedAt > snapshot.preparedAt { return }
        sharedTrip = snapshot
    }

    @MainActor
    func refreshWalkingTimeEstimate(origin: Station, force: Bool) async {
        await travelEstimates.refreshWalkingTimeEstimate(origin: origin, force: force, context: { travelEstimateContext })
    }

    @MainActor
    func refreshDriveTimeEstimate(origin: Station, force: Bool) async {
        await travelEstimates.refreshDriveTimeEstimate(origin: origin, force: force, context: { travelEstimateContext })
    }

    @MainActor
    func refreshAll(forceSpecialScheduleRefresh: Bool = false, forceLocationRefresh: Bool = false) async {
        applyCachedSpecialSchedules()
        refreshDepartures()
        await refreshCoordinator.refresh(requestLocation: {
            if LocationInteractionPolicy.isAuthorized(locationProvider.authorizationStatus) {
                locationProvider.requestLocation(force: forceLocationRefresh)
            }
            updateReachabilityLocationIfNeeded(locationProvider.currentLocation, force: true)
        }, specialSchedules: {
            await schedule.specialSchedules.refreshNow(for: schedule.selectedScheduleDate, force: forceSpecialScheduleRefresh)
            guard !Task.isCancelled else { return }
            applyCachedSpecialSchedules()
            refreshDepartures()
            requestWidgetReload(reason: "Special schedules refreshed")
        }, scheduleFeed: {
            await refreshScheduleFeed()
        }, alerts: {
            await alertProvider.refreshNow()
        }, travelEstimates: {
            guard let origin = route.selectedStation(route.originId) else { return }
            // Launch and foreground callbacks may follow an already completed location refresh.
            // Only explicit user refreshes should bypass fresh estimates and retry limits.
            async let walking: Void = refreshWalkingTimeEstimate(origin: origin, force: forceLocationRefresh)
            async let driving: Void = refreshDriveTimeEstimate(origin: origin, force: forceLocationRefresh)
            _ = await (walking, driving)
            guard !Task.isCancelled else { return }
            refreshDepartures()
            requestWidgetReload(reason: "Travel estimates refreshed")
        })
    }

}

struct ArrivalAnnouncement: Identifiable, Equatable {
    let id = UUID()
    let stationName: String
    let returnStationName: String
    var inferredArrival = false
}
