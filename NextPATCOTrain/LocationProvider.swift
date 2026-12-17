import Observation
import CoreLocation
import Foundation
import WidgetKit
#if os(iOS)
import UIKit
#endif

#if os(iOS)
@MainActor
enum WidgetProximityPublisher {
    private static var last: (revision: Int, change: WidgetApproachMonitor.Change, date: Date)?

    static func publish(_ change: WidgetApproachMonitor.Change, revision: Int, fix: CLLocation,
                        observed: Date, prepared: SharedTripState.Snapshot? = nil) async {
        guard DestinationRegionMonitor.shared.hasHomeWidget,
              WidgetReachabilitySettings.isEnabled, LocationGuidancePolicy.isUsable(fix) else { return }
        let snapshot: SharedTripState.Snapshot?
        if let prepared {
            snapshot = prepared
        } else {
            snapshot = await SharedTripState.prepare(routeRevision: revision, location: fix)?.snapshot
        }
        guard let snapshot, snapshot.routeRevision == revision,
              await SharedStorageExecutor.run({ SharedRouteCoordinator.current()?.revision }) == revision,
              DestinationRegionMonitor.shared.hasHomeWidget, WidgetReachabilitySettings.isEnabled else { return }
        let now = Date()
        if let last, last.revision == revision, last.change == change,
           (0..<15).contains(now.timeIntervalSince(last.date)) { return }
        last = (revision, change, now)
        if change == .began || change == .progress { WidgetPowerPolicy.approached(at: fix.timestamp) }
        if change == .began || change == .progress || change == .entered {
            WidgetCommutePattern.record(at: fix.timestamp)
        }
        if UIApplication.shared.applicationState == .active {
            WidgetReloadCoordinator.shared.sendReload(change.rawValue, observed: observed, homeOnly: true)
            return
        }
        WidgetRefreshHealth.recordActivity(.reload, reason: change.rawValue, observed: observed)
        InstalledWidgets.reload(.home)
    }
}

@MainActor
final class DestinationRegionMonitor: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = DestinationRegionMonitor()
    private let manager = CLLocationManager()
    private let prefix = "patco.station."
    private var monitoringChanges = false
    var hasHomeWidget: Bool { InstalledWidgets.current.contains(.home) }
    private var configurationCheck: Task<Void, Never>?
    private var lastApproach: (revision: Int, date: Date)?
    private var mayRequestAuthorization = false
    private let actions = MainActorSerialActions()
    var onArrival: (() -> Void)?

    private override init() {
        super.init()
        manager.delegate = self
        // This singleton lives for the lifetime of the host process.
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(), { _, _, _, _, _ in
                Task { @MainActor in DestinationRegionMonitor.shared.refreshWidgetMonitoring() }
            }, WidgetPowerPolicy.activitySignal as CFString, nil, .deliverImmediately)
    }

    @discardableResult
    func refreshWidgetMonitoring(foreground: Bool = false) -> Task<Void, Never> {
        if foreground {
            InstalledWidgets.beginHostCheck()
            foregroundPending = true
        }
        if let configurationCheck { return configurationCheck }
        let check = Task {
            let installed = await InstalledWidgets.refresh()
            configurationCheck = nil
            if installed.isEmpty {
                WidgetReloadCoordinator.shared.cancelPending()
            } else if foregroundPending {
                WidgetPowerPolicy.interacted()
                WidgetRefreshHealth.recordActivity(.foreground)
                WidgetReloadCoordinator.shared.sendReload("Main screen opened", batch: true)
            }
            foregroundPending = false
            applyWidgetMonitoring()
        }
        configurationCheck = check
        return check
    }

    private var foregroundPending = false

    private func applyWidgetMonitoring() {
        let enabled = hasHomeWidget && WidgetPowerPolicy.current().monitorApproach(installed: hasHomeWidget,
            authorized: manager.authorizationStatus == .authorizedAlways, enabled: WidgetReachabilitySettings.isEnabled)
            && CLLocationManager.significantLocationChangeMonitoringAvailable()
        // A prior process may have registered the service before being terminated.
        if enabled && !monitoringChanges { manager.startMonitoringSignificantLocationChanges() }
        if !enabled {
            manager.stopMonitoringSignificantLocationChanges()
            lastApproach = nil
        }
        monitoringChanges = enabled
    }

    func start(requestAuthorization: Bool = false) {
        refreshWidgetMonitoring()
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            WidgetCommutePattern.clear()
        }
        mayRequestAuthorization = mayRequestAuthorization || requestAuthorization
        if manager.authorizationStatus == .authorizedWhenInUse, mayRequestAuthorization,
           !UserDefaults.standard.bool(forKey: "destinationGeofenceAlwaysRequested") {
            UserDefaults.standard.set(true, forKey: "destinationGeofenceAlwaysRequested")
            manager.requestAlwaysAuthorization()
        }
        guard manager.authorizationStatus == .authorizedAlways,
              CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
                for region in manager.monitoredRegions where region.identifier.hasPrefix(prefix) {
                    manager.stopMonitoring(for: region)
                }
            }
            return
        }
        // Register the small station set so widget-only route changes work without launching the app.
        // Origin events update widget guidance; only destination events may reverse the route.
        let stations = PATCOScheduleStore().stations
        let identifiers = Set(stations.map { prefix + $0.id })
        for region in manager.monitoredRegions where region.identifier.hasPrefix(prefix) && !identifiers.contains(region.identifier) {
            manager.stopMonitoring(for: region)
        }
        let existing = Set(manager.monitoredRegions.map(\.identifier))
        for station in stations.prefix(20) where !existing.contains(prefix + station.id) {
            let region = CLCircularRegion(center: station.coordinate,
                radius: LocationGuidancePolicy.stationRadiusMeters, identifier: prefix + station.id)
            region.notifyOnEntry = true
            region.notifyOnExit = true
            manager.startMonitoring(for: region)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { start() }

    // Foreground fixes already flow through WidgetApproachMonitor. Don't start
    // continuous updates or infer an approach from a coarse cell transition.
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard monitoringChanges else { return }
        let check = refreshWidgetMonitoring()
        guard UIApplication.shared.applicationState != .active,
              let fix = locations.last, LocationGuidancePolicy.isUsable(fix, maxAge: LocationThresholds.Guidance.stationSelectionAge),
              (0...50).contains(fix.horizontalAccuracy) else { return }
        actions.submit {
            await check.value
            guard self.monitoringChanges, self.manager.authorizationStatus == .authorizedAlways,
                  WidgetReachabilitySettings.isEnabled,
                  let trip = await SharedTripState.currentAsync(), let prior = trip.guidance,
                  let mode = prior.mode, fix.timestamp > prior.location.timestamp,
                  WidgetTimelinePolicy.isApproaching(fix, since: prior.location.location,
                      origin: trip.origin.location, driving: mode == .driving, now: Date()) else { return }
            if let last = self.lastApproach, last.revision == trip.routeRevision,
               Date().timeIntervalSince(last.date) < WidgetTimelinePolicy.movingRefreshInterval { return }
            self.lastApproach = (trip.routeRevision, Date())
            SharedCurrentLocationCache.save(fix)
            await WidgetProximityPublisher.publish(.began, revision: trip.routeRevision,
                                                   fix: fix, observed: fix.timestamp)
        }
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard manager.authorizationStatus == .authorizedAlways,
              region.identifier.hasPrefix(prefix) else { return }
        let stationId = String(region.identifier.dropFirst(prefix.count))
        actions.submit { await self.entered(stationId) }
    }

    private func entered(_ stationId: String) async {
        guard manager.authorizationStatus == .authorizedAlways else { return }
        let store = PATCOScheduleStore()
        let stations = store.stations
        let location = manager.location
        if await handleOrigin(stationId, entering: true, fix: location, stations: stations) { return }
        guard let route = await SharedStorageExecutor.run({ () -> SharedRouteCoordinator.Route? in
            guard let previous = SharedRouteCoordinator.current(), stationId == previous.destinationId,
                  let route = SharedRouteCoordinator.destinationRegionEntered(stationId: stationId,
                    expectedRevision: previous.revision, stations: stations, location: location),
                  route.revision == previous.revision + 1, route.event == .backgroundArrival,
                  route.originId == stationId else { return nil }
            return route
        }) else {
            ArrivalDiagnostics.record("Destination geofence not confirmed",
                detail: "Station \(stationId); route and tracking unchanged. Requires current destination, unsuppressed arrival, and a reading newer than route selection, at most 15 sec old, accuracy <=50 m, uncertainty circle inside 150 m, and an unambiguous station. Reading: \(location.map { "age \(Int(Date().timeIntervalSince($0.timestamp))) sec; accuracy \($0.horizontalAccuracy) m" } ?? "unavailable")")
            return
        }
        SharedJourneyTracking.end()
        onArrival?()
        if let location, LocationGuidancePolicy.isUsable(location) {
            SharedCurrentLocationCache.save(location)
        }
        ArrivalDiagnostics.record("Destination geofence entered", detail: "\(stationId); return route revision \(route.revision); confirmed by fresh precise destination location")
        await refreshWidgetMonitoring().value
        if !InstalledWidgets.current.isEmpty {
            _ = await SharedTripState.prepare(routeRevision: route.revision, location: location, locationAllowed: true)
            SharedWidgetDiagnostics.recordReloadRequest(action: "Destination geofence arrival")
            WidgetRefreshHealth.recordActivity(.reload, reason: "Destination geofence arrival", observed: location?.timestamp)
            InstalledWidgets.reload()
        }
        if let station = store.stations.first(where: { $0.id == stationId }) {
            Task { @MainActor in await PATCOLiveActivityStarter.endActivities(arrivingAt: station.name) }
        }
    }

    private func handleOrigin(_ id: String, entering: Bool, fix: CLLocation?, stations: [Station]) async -> Bool {
        guard let route = await SharedStorageExecutor.run({ SharedRouteCoordinator.current() }),
              route.originId == id else { return false }
        await refreshWidgetMonitoring().value
        guard hasHomeWidget, WidgetReachabilitySettings.isEnabled else { return true }
        guard let fix, fix.timestamp >= route.updatedAt,
              let origin = stations.first(where: { $0.id == id }),
              entering ? LocationGuidancePolicy.detectedStation(fix, stations: stations)?.id == id
                       : LocationGuidancePolicy.hasLeftStation(fix, station: origin.location),
              manager.authorizationStatus == .authorizedAlways else { return true }
        SharedCurrentLocationCache.save(fix)
        await WidgetProximityPublisher.publish(entering ? .entered : .exited, revision: route.revision,
                                               fix: fix, observed: fix.timestamp)
        return true
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard manager.authorizationStatus == .authorizedAlways,
              region.identifier.hasPrefix(prefix) else { return }
        let stationId = String(region.identifier.dropFirst(prefix.count))
        actions.submit {
            guard self.manager.authorizationStatus == .authorizedAlways else { return }
            if await self.handleOrigin(stationId, entering: false, fix: self.manager.location,
                                       stations: PATCOScheduleStore().stations) { return }
            await SharedStorageExecutor.run {
                guard let route = SharedRouteCoordinator.current() else { return }
                SharedRouteCoordinator.destinationRegionExited(stationId: stationId, expectedRevision: route.revision)
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        ArrivalDiagnostics.record("Geofence monitoring failed", detail: "\(region?.identifier ?? "unknown"): \(error.localizedDescription)")
    }
}
#endif

protocol LocationManaging: AnyObject {
    var delegate: CLLocationManagerDelegate? { get set }
    var authorizationStatus: CLAuthorizationStatus { get }
    var desiredAccuracy: CLLocationAccuracy { get set }
    var distanceFilter: CLLocationDistance { get set }
    var pausesLocationUpdatesAutomatically: Bool { get set }
    var allowsBackgroundLocationUpdates: Bool { get set }
    var showsBackgroundLocationIndicator: Bool { get set }
    func requestWhenInUseAuthorization()
    func requestLocation()
    func startUpdatingLocation()
    func stopUpdatingLocation()
}

#if os(iOS)
extension CLLocationManager: LocationManaging {}
#endif

private final class LocationTimeoutTarget: NSObject {
    let action: () -> Void
    init(action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
}

@Observable
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private(set) var authorizationStatus: CLAuthorizationStatus
    private(set) var currentLocation: CLLocation?
    private(set) var safetyLocation: SafetyLocationEstimator?
    @ObservationIgnored private var recentSafetySamples: [(fix: CLLocation, received: Date)] = []
    private(set) var errorMessage: String?
    private(set) var lastUpdatedAt: Date?

    private let manager: any LocationManaging
    private let now: () -> Date
    private let scheduleTimeout: (TimeInterval, @escaping () -> Void) -> () -> Void
    private let trackingChanged: (Date?, Bool) -> Void
    private let clearCachedLocation: () -> Void
    private let expireActivities: () -> Void
    private let recordError: (Error) -> Void
    private let journeySession: () -> JourneyProgressSession?
    private var reconciledJourney: JourneyProgressSession?
    var isInBackground = false {
        didSet { configureSampling() }
    }
    var isBrowsing = false {
        didSet {
            guard oldValue != isBrowsing else { return }
            configureSampling()
        }
    }
    var idleBrowsing: Bool {
        isBrowsing && !isInBackground && !isSafetyLocationVisible && journeyTrackingDeadline == nil
            && journeySession()?.isActive() != true
    }
    private var isSafetyLocationVisible: Bool { safetyLocation != nil }

    func beginSafetyLocation(stations: [Station]) {
        var estimator = SafetyLocationEstimator(stations: stations)
        if LocationInteractionPolicy.isAuthorized(manager.authorizationStatus) {
            for sample in recentSafetySamples {
                estimator.observe(sample.fix, at: sample.received)
            }
        }
        safetyLocation = estimator
        configureSampling()
    }

    func endSafetyLocation() {
        safetyLocation = nil
        configureSampling()
    }

    private func clearSafetyLocation() {
        recentSafetySamples.removeAll()
        safetyLocation?.reset()
    }

    var onLocationUpdate: ((CLLocation) -> Void)?
    var onLocationUnavailable: (() -> Void)?
    private var cancelJourneyTimeout: (() -> Void)?
    private(set) var journeyTrackingDeadline: Date?
    private var journeyStations: [CLLocation] = []
    private var trackedJourneyKey: String?
    private var lastActivityExpirationCheck: Date?
    private var isUpdatingLocation = false
    private var lastLocationRequestAt: Date?
    private let automaticRequestInterval: TimeInterval = 15
    private var automaticClaim: SharedRefreshClaim?

    // A widget fix can supply travel guidance, never a new journey or Safety observation.
    var guidanceLocation: CLLocation? {
        guard LocationInteractionPolicy.isAuthorized(manager.authorizationStatus) else { return nil }
        guard let cached = SharedCurrentLocationCache.automaticFix(at: now()),
              cached.timestamp > (currentLocation?.timestamp ?? .distantPast) else { return currentLocation }
        return cached
    }

    /// Shared startup/foreground entry point; location never waits on schedule networking.
    #if os(iOS)
    @MainActor
    #endif
    func refreshForForeground() {
        isInBackground = false
        guard LocationInteractionPolicy.isAuthorized(authorizationStatus) else { return }
        startUpdatingLocation()
        requestLocation(force: false)
    }

    func beginJourneyTracking(stations: [Station] = [], session: JourneyProgressSession? = nil) {
        let startedAt = now()
        var deadline = startedAt.addingTimeInterval(2 * 60 * 60)
        if let session = session ?? journeySession() ?? reconciledJourney, session.isActive(at: startedAt) {
            trackedJourneyKey = session.key
            deadline = min(deadline, ScheduledTripExpiration.deadline(arrivalDate: session.arrival))
        }
        if !stations.isEmpty { journeyStations = stations.map(\.location) }
        guard !isInBackground,
              LocationInteractionPolicy.isAuthorized(manager.authorizationStatus) else { return }
        if let existing = journeyTrackingDeadline, existing <= deadline { return }
        cancelJourneyTimeout?()
        journeyTrackingDeadline = deadline
        trackingChanged(journeyTrackingDeadline, true)
        configureSampling()
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        cancelJourneyTimeout = scheduleTimeout(deadline.timeIntervalSince(startedAt)) { [weak self] in self?.endJourneyTracking() }
    }

    @objc func endJourneyTracking() {
        endJourneyTracking(reloadWidgets: true)
    }

    func endJourneyTracking(reloadWidgets: Bool) {
        let wasTracking = journeyTrackingDeadline != nil
        cancelJourneyTimeout?()
        cancelJourneyTimeout = nil
        journeyTrackingDeadline = nil
        trackedJourneyKey = nil
        // Arrival callers publish the return route and reload both widgets afterward.
        trackingChanged(nil, wasTracking && reloadWidgets)
        configureSampling()
        manager.allowsBackgroundLocationUpdates = false
        if isInBackground { stopManagerUpdates() }
    }

    func reconcileSharedRoute(_ route: SharedRouteCoordinator.Route, previousRevision: Int?) {
        reconciledJourney = route.journey
        if let trackedJourneyKey, route.journey?.key == trackedJourneyKey,
           route.journey?.termination != nil || route.journey?.completed == true {
            endJourneyTracking()
            return
        }
        guard journeyTrackingDeadline != nil, let previousRevision, route.revision > previousRevision else { return }
        if route.endsJourneyTracking || route.journey?.termination != nil {
            endJourneyTracking()
        }
    }

    override convenience init() {
        #if os(iOS)
        self.init(manager: CLLocationManager())
        #else
        fatalError("Inject a location manager in command-line tests")
        #endif
    }

    init(manager: any LocationManaging, now: @escaping () -> Date = Date.init,
         journeySession: @escaping () -> JourneyProgressSession? = { nil },
         scheduleTimeout: @escaping (TimeInterval, @escaping () -> Void) -> () -> Void = { interval, action in
             let target = LocationTimeoutTarget(action: action)
             let timer = Timer.scheduledTimer(timeInterval: interval, target: target,
                 selector: #selector(LocationTimeoutTarget.fire), userInfo: nil, repeats: false)
             return { timer.invalidate() }
         },
         trackingChanged: @escaping (Date?, Bool) -> Void = { deadline, reloadWidgets in
             if let deadline { SharedJourneyTracking.begin(until: deadline) } else { SharedJourneyTracking.end() }
             if reloadWidgets { InstalledWidgets.reload(.lock) }
         },
         clearCachedLocation: @escaping () -> Void = { SharedCurrentLocationCache.clear() },
         expireActivities: @escaping () -> Void = {
             #if os(iOS)
             Task { @MainActor in await PATCOLiveActivityStarter.endExpiredActivities() }
             #endif
         }, recordError: @escaping (Error) -> Void = { error in
             ArrivalDiagnostics.record("Location request failed", detail: "\((error as NSError).domain), code \((error as NSError).code)")
         }) {
        self.manager = manager
        self.journeySession = journeySession
        self.now = now
        self.scheduleTimeout = scheduleTimeout
        self.trackingChanged = trackingChanged
        self.clearCachedLocation = clearCachedLocation
        self.expireActivities = expireActivities
        self.recordError = recordError
        authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 25
        manager.pausesLocationUpdatesAutomatically = true
    }

    private func configureSampling() {
        // A movement filter or automatic pause can suppress the stopped fixes needed for dwell confirmation.
        let active = LocationInteractionPolicy.shouldRunUpdates(authorization: manager.authorizationStatus,
            isForeground: !isInBackground, trackingDeadline: journeyTrackingDeadline, now: now())
        // Preserve frequent arrival fixes near stations; reduce sampling between stops.
        let nearStation = !isInBackground || (currentLocation.map { location in
            journeyStations.isEmpty || !LocationGuidancePolicy.isUsable(location, maxAge: 180, now: now())
                || journeyStations.contains { location.distance(from: $0) <= 750 + max(0, location.horizontalAccuracy) }
        } ?? true)
        let safetySampling = isSafetyLocationVisible && !isInBackground
            && LocationInteractionPolicy.isAuthorized(manager.authorizationStatus)
        let precise = safetySampling || (active && (!isInBackground || nearStation))
        let distanceFilter = idleBrowsing ? 25.0 : precise ? kCLDistanceFilterNone : active ? 100.0 : 25.0
        let accuracy = precise ? kCLLocationAccuracyBest : kCLLocationAccuracyNearestTenMeters
        if manager.distanceFilter != distanceFilter { manager.distanceFilter = distanceFilter }
        if manager.desiredAccuracy != accuracy { manager.desiredAccuracy = accuracy }
        if manager.pausesLocationUpdatesAutomatically != !active {
            manager.pausesLocationUpdatesAutomatically = !active
        }
    }

    #if os(iOS)
    @MainActor
    #endif
    func requestLocation(force: Bool = true) {
        if LocationInteractionPolicy.isAuthorized(manager.authorizationStatus) {
            let requestedAt = now()
            if !force {
                if let currentLocation,
                   LocationGuidancePolicy.isUsable(currentLocation, maxAge: automaticRequestInterval, now: requestedAt) { return }
                if let lastLocationRequestAt,
                   (0..<automaticRequestInterval).contains(requestedAt.timeIntervalSince(lastLocationRequestAt)) { return }
            }
            lastLocationRequestAt = requestedAt
            #if os(iOS)
            if !force, isUpdatingLocation, !isSafetyLocationVisible, journeyTrackingDeadline == nil,
               !SharedCurrentLocationCache.freshLocationRequired {
                guard SharedCurrentLocationCache.automaticFix(at: requestedAt) == nil else { return }
                Task { @MainActor [weak self] in
                    let claim = await SharedRefreshClaim.acquire(.location)
                    guard let self, self.lastLocationRequestAt == requestedAt, self.isUpdatingLocation,
                          LocationInteractionPolicy.isAuthorized(self.manager.authorizationStatus),
                          SharedCurrentLocationCache.automaticFix(at: self.now()) == nil else {
                        claim?.release()
                        return
                    }
                    // The foreground stream stays active if the widget owns the one-shot.
                    guard let claim else { return }
                    self.automaticClaim = claim
                    self.manager.requestLocation()
                }
                return
            }
            #endif
            manager.requestLocation()
            return
        }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            errorMessage = "Location is off. Pick a station manually."
        default:
            errorMessage = "Location status is unavailable."
        }
    }

    func startUpdatingLocation() {
        configureSampling()
        if LocationInteractionPolicy.isAuthorized(manager.authorizationStatus) {
            if LocationInteractionPolicy.shouldRunUpdates(authorization: manager.authorizationStatus,
                isForeground: !isInBackground, trackingDeadline: journeyTrackingDeadline, now: now()) {
                startManagerUpdatesIfNeeded()
            }
            return
        }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            errorMessage = "Location is off. Pick a station manually."
        default:
            errorMessage = "Location status is unavailable."
        }
    }

    func stopUpdatingLocation() {
        guard !LocationInteractionPolicy.shouldRunUpdates(authorization: manager.authorizationStatus,
            isForeground: false, trackingDeadline: journeyTrackingDeadline, now: now()) else { return }
        stopManagerUpdates()
    }

    func refreshSafetyLocationIfNeeded() {
        guard isSafetyLocationVisible, !isInBackground,
              LocationInteractionPolicy.isAuthorized(manager.authorizationStatus) else { return }
        configureSampling()
        // A coarse fix is still evidence of delivery. Restart only a stalled
        // stream; the estimator separately decides whether a fix is safe to show.
        if let last = recentSafetySamples.last?.fix,
           (0...LocationThresholds.Station.maximumAge).contains(now().timeIntervalSince(last.timestamp)) {
            startManagerUpdatesIfNeeded()
            return
        }
        // The manager can be marked active even after delivery stalls.
        // Never interrupt continuous journey tracking to recover the Safety tab.
        if isUpdatingLocation && journeyTrackingDeadline == nil {
            stopManagerUpdates()
        }
        if isUpdatingLocation {
            manager.startUpdatingLocation()
        } else {
            startManagerUpdatesIfNeeded()
        }
    }

    private func startManagerUpdatesIfNeeded() {
        guard !isUpdatingLocation else { return }
        isUpdatingLocation = true
        manager.startUpdatingLocation()
    }

    private func stopManagerUpdates() {
        isUpdatingLocation = false
        automaticClaim?.release()
        automaticClaim = nil
        lastLocationRequestAt = nil
        manager.stopUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationDidChange()
    }

    func authorizationDidChange() {
        authorizationStatus = manager.authorizationStatus
        configureSampling()
        if LocationInteractionPolicy.isAuthorized(authorizationStatus) {
            if LocationInteractionPolicy.shouldRunUpdates(authorization: authorizationStatus,
                isForeground: !isInBackground, trackingDeadline: journeyTrackingDeadline, now: now()) {
                startManagerUpdatesIfNeeded()
            } else {
                stopManagerUpdates()
            }
        } else {
            endJourneyTracking()
            stopManagerUpdates()
            currentLocation = nil
            clearSafetyLocation()
            lastUpdatedAt = nil
            clearCachedLocation()
            onLocationUnavailable?()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        receivedLocations(locations)
    }

    func receivedLocations(_ locations: [CLLocation]) {
        guard LocationInteractionPolicy.isAuthorized(manager.authorizationStatus) else { return }
        let orderedLocations = locations.count < 2 ? locations : locations.sorted { $0.timestamp < $1.timestamp }
        guard let latest = orderedLocations.last else { return }
        let receivedAt = now()
        if lastActivityExpirationCheck.map({ receivedAt.timeIntervalSince($0) < 0
            || receivedAt.timeIntervalSince($0) >= 30 }) ?? true {
            lastActivityExpirationCheck = receivedAt
            expireActivities()
        }
        // Keep a small in-memory window for opening Safety mid-trip. Run the
        // track projection only while the screen is visible, never for widget fixes.
        for fix in orderedLocations where fix.timestamp <= receivedAt {
            guard fix.timestamp > (recentSafetySamples.last?.fix.timestamp ?? .distantPast) else { continue }
            recentSafetySamples.append((fix, receivedAt))
            safetyLocation?.observe(fix, at: receivedAt)
        }
        recentSafetySamples.removeAll {
            receivedAt.timeIntervalSince($0.fix.timestamp) > SafetyLocationEstimator.historyLimit
        }
        if recentSafetySamples.count > 24 {
            // Keep the last precise sample through a long sequence of tunnel noise.
            let tail = recentSafetySamples.count - 22
            let anchor = recentSafetySamples.lastIndex {
                CurrentStationEvidence.isPresenceReading($0.fix, now: $0.received)
            }
            if let anchor, anchor < tail {
                recentSafetySamples.removeSubrange((anchor + 1)..<tail)
                recentSafetySamples.removeFirst(max(0, anchor - 1))
            } else {
                recentSafetySamples.removeFirst(recentSafetySamples.count - 24)
            }
        }
        currentLocation = latest
        if let claim = automaticClaim {
            SharedCurrentLocationCache.save(latest)
            claim.release()
            automaticClaim = nil
        }
        configureSampling()
        lastUpdatedAt = receivedAt
        if errorMessage != nil { errorMessage = nil }
        // SwiftUI can coalesce published changes; deliver each distinct fix directly for stop evidence.
        var deliveredAt: Date?
        for location in orderedLocations where location.timestamp != deliveredAt {
            deliveredAt = location.timestamp
            onLocationUpdate?(location)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        receivedError(error)
    }

    func receivedError(_ error: Error) {
        automaticClaim?.release()
        automaticClaim = nil
        onLocationUnavailable?()
        recordError(error)
        if let locationError = error as? CLError {
            switch locationError.code {
            case .denied:
                clearSafetyLocation()
                errorMessage = "Location is off. Pick a station manually."
            case .locationUnknown, .network:
                errorMessage = "Could not find your location. Try again or pick a station."
            default:
                errorMessage = "Location is unavailable. Pick a station manually."
            }
        } else {
            errorMessage = "Location is unavailable. Pick a station manually."
        }
    }
}
