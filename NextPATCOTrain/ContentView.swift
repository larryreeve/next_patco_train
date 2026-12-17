import SwiftUI
import Combine
import CoreLocation

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = HomeScreenModel()
    @StateObject private var upgradePolicy = UpgradePolicyController()
    @State private var upgradeCheckTime = Date()

    private var requiresUpgrade: Bool {
        upgradePolicy.requiredUpdate != nil && model.tripProgress.session?.isActive(at: upgradeCheckTime) != true
    }
    private let refreshTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()
    @State private var nextAlertCheck = Date().addingTimeInterval(120)
    @State private var nextScheduleCheck = Date().addingTimeInterval(60)

    private var lifecycleContent: some View {
        AnyView(HomeScreenContent(model: model))
            .onAppear {
                model.scenePhase = scenePhase
                BluetoothStationObserver.shared.update(session: model.tripProgress.session, foreground: scenePhase == .active,
                    location: model.locationProvider.currentLocation, lifecycle: String(describing: scenePhase))
                SharedWidgetDiagnostics.record("App opened", detail: "Main screen appeared")
                model.route.applyDefaultsIfNeeded()
                model.locationProvider.onLocationUpdate = { [weak screenModel = model] location in
                    guard let screenModel else { return }
                    BluetoothStationObserver.shared.update(session: screenModel.tripProgress.session,
                        foreground: screenModel.scenePhase == .active, location: location, lifecycle: String(describing: screenModel.scenePhase))
                    screenModel.handleLocationUpdate(location)
                }
                model.locationProvider.onLocationUnavailable = { [weak screenModel = model] in
                    guard let screenModel else { return }
                    BluetoothStationObserver.shared.update(session: screenModel.tripProgress.session,
                        foreground: screenModel.scenePhase == .active, location: nil, lifecycle: String(describing: screenModel.scenePhase))
                }
                DestinationRegionMonitor.shared.onArrival = { [weak screenModel = model] in
                    guard let screenModel else { return }
                    screenModel.locationProvider.endJourneyTracking(reloadWidgets: false)
                    screenModel.refreshDepartures()
                }
                model.prepareLocationAccess()
                if scenePhase != .active {
                    model.applyCachedSpecialSchedules()
                    model.refreshDepartures()
                }
                // onChange is not an initial-value callback. Recover existing widgets
                // even when this view first appears in an already-active scene.
                model.requestForegroundReload(reason: "Main screen opened")
                model.refreshForForeground()
            }
            .onReceive(refreshTimer) { now in
                guard scenePhase == .active else { return }
                if upgradePolicy.requiredUpdate != nil { upgradeCheckTime = now }
                if now.addingTimeInterval(1) >= nextAlertCheck {
                    nextAlertCheck = now.addingTimeInterval(120)
                    model.alertProvider.refresh()
                }
                if now.addingTimeInterval(1) >= nextScheduleCheck {
                    nextScheduleCheck = now.addingTimeInterval(60)
                    if model.schedule.isViewingToday {
                        model.schedule.specialSchedules.refresh()
                    } else {
                        Task { await model.checkFutureSpecialSchedule(for: model.schedule.selectedScheduleDate) }
                    }
                }
                if model.route.estimatedStationAt.map({ Date().timeIntervalSince($0) > 15 }) ?? (model.locationProvider.currentLocation.map({
                    !CurrentStationEvidence.isPresenceReading($0, now: Date())
                        || (model.route.currentStationId != nil && model.route.stationAtCurrentLocation($0)?.id != model.route.currentStationId)
                }) ?? true) {
                    model.route.clearExpiredStationSelection()
                }
                if model.schedule.selectedScheduleDate < model.schedule.patcoCalendar.startOfDay(for: Date()) {
                    model.schedule.selectedScheduleDate = Date()
                }
                model.applyCachedSpecialSchedules()
                model.refreshDepartures()
                model.route.completeDestinationArrivalIfNeeded()
                guard !model.locationProvider.idleBrowsing else { return }
                // Continuous updates already supply arrival fixes; request only when they have gone stale.
                if let location = model.locationProvider.currentLocation,
                   LocationGuidancePolicy.isUsable(location, maxAge: 15) { return }
                guard model.locationProvider.authorizationStatus == .authorizedAlways
                        || model.locationProvider.authorizationStatus == .authorizedWhenInUse else {
                    return
                }
                model.locationProvider.requestLocation(force: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: PATCOLiveActivityStarter.activityDidChangeNotification)) { _ in
                model.liveTripRevision += 1
            }
            .onChange(of: scenePhase, initial: true) { old, phase in
                if phase == .active {
                    DestinationRegionMonitor.shared.refreshWidgetMonitoring(foreground: true)
                }
                if old == phase {
                    return
                }
                BluetoothStationObserver.shared.update(session: model.tripProgress.session, foreground: phase == .active,
                    location: model.locationProvider.currentLocation, lifecycle: String(describing: phase))
                model.handleScenePhaseChange(phase)
            }
            .onReceive(model.tripProgress.$session) { session in
                if let session, session.completed {
                    DepartureReminders.shared.endTrip(departure: session.departure, origin: session.originName, destination: session.destinationName)
                }
                BluetoothStationObserver.shared.update(session: session, foreground: scenePhase == .active,
                    location: model.locationProvider.currentLocation, lifecycle: String(describing: scenePhase))
            }
            .onReceive(model.tripProgress.$progress) { progress in
                let detected = Set(progress.detectedStationIds.compactMap {
                    model.schedule.store.station(for: $0)?.name
                })
                BluetoothStationObserver.shared.updateGPSStations(detected, journeyID: model.tripProgress.tripKey)
            }
            .onReceive(BluetoothStationObserver.shared.$marks) { marks in
                Task { @MainActor in
                    await model.completeBluetoothDestinationIfNeeded(marks)
                }
            }
            .onChange(of: model.schedule.store.stations) { _, _ in
                model.route.applyDefaultsIfNeeded()
                model.route.applyNearestStation(model.locationProvider.currentLocation)
                model.refreshDepartures()
            }
            .onChange(of: model.savedRouteStore.routes) { _, _ in
                model.refreshDepartures()
            }
            .onChange(of: model.route.originId) { _, _ in
                model.refreshDepartures()
                model.resolvePendingDepartureDeepLink()
            }
            .onChange(of: model.route.destinationId) { _, _ in
                model.refreshDepartures()
                model.resolvePendingDepartureDeepLink()
            }
            .onChange(of: model.schedule.selectedScheduleDate) { _, _ in
                model.applyCachedSpecialSchedules()
                model.refreshDepartures()
                if model.schedule.isViewingToday,
                   (model.locationProvider.authorizationStatus == .authorizedAlways
                    || model.locationProvider.authorizationStatus == .authorizedWhenInUse) {
                    model.locationProvider.requestLocation(force: false)
                }
            }
            .task(id: model.schedule.patcoCalendar.startOfDay(for: model.schedule.selectedScheduleDate)) {
                guard !model.schedule.isViewingToday else {
                    model.schedule.isCheckingFutureSpecialSchedule = false
                    model.schedule.futureSpecialScheduleCheckFailed = false
                    return
                }
                await model.checkFutureSpecialSchedule(for: model.schedule.selectedScheduleDate)
            }
    }


    var body: some View {
        return AnyView(lifecycleContent)
            .environmentObject(upgradePolicy)
            .task { await upgradePolicy.check() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                upgradeCheckTime = Date()
                Task { await upgradePolicy.check() }
            }
            .fullScreenCover(isPresented: Binding(get: { requiresUpgrade }, set: { _ in })) {
                RequiredUpgradeView(controller: upgradePolicy)
                    .interactiveDismissDisabled()
            }
            .onChange(of: model.locationProvider.authorizationStatus) { _, status in
                guard status != .authorizedAlways && status != .authorizedWhenInUse else { return }
                SharedCurrentLocationCache.clear()
                let revokedAt = Date()
                Task {
                    await SharedStorageExecutor.run {
                        SharedTravelTimeEstimateCache.clear(mode: .walking, ifNotNewerThan: revokedAt)
                        SharedTravelTimeEstimateCache.clear(mode: .driving, ifNotNewerThan: revokedAt)
                    }
                }
                model.handleLocationUpdate(nil)
                model.requestWidgetReload(reason: "Location permission revoked", force: true)
            }
            .onChange(of: model.schedule.specialSchedules.resultRevision) { _, _ in
                model.applyCachedSpecialSchedules()
                model.refreshDepartures()
                model.requestWidgetReload(reason: "Special schedule changed")
            }
            .onOpenURL { url in
                model.handleDeepLink(url)
            }
            .patcoDialog("Enable Location?", isPresented: $model.isShowingLocationPermissionExplanation,
                         message: "Enable location to estimate which trains you can reach and identify when you’re at a PATCO station.",
                         confirm: "Enable Location", cancel: "Not Now",
                         onCancel: { model.hasSeenLocationPermissionExplanation = true }, action: {
                model.hasSeenLocationPermissionExplanation = true
                model.requestLocationAccess()
            })
    }

}

private struct RequiredUpgradeView: View {
    @ObservedObject var controller: UpgradePolicyController
    @Environment(\.openURL) private var openURL
    @State private var openFailed = false

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "arrow.down.app")
                .font(.system(size: 44))
                .accessibilityHidden(true)
            Text("Update Required").font(.title2.bold())
            Text(controller.requiredUpdate?.message ?? "Please update Next PATCO Train to continue.")
                .multilineTextAlignment(.center)
            Button(controller.isTestFlight ? "Open TestFlight" : "Update in App Store") {
                let url = controller.isTestFlight
                    ? URL(string: "itms-beta://")!
                    : URL(string: "https://apps.apple.com/app/id6807586066")!
                openURL(url) { accepted in openFailed = !accepted }
            }
            .buttonStyle(PATCOPrimaryButtonStyle())
            .accessibilityIdentifier("upgrade.update")
            Button("Check Again") { Task { await controller.check() } }
                .buttonStyle(PATCOToolbarButtonStyle())
            .disabled(controller.isChecking)
                .accessibilityIdentifier("upgrade.checkAgain")
            if controller.isChecking { ProgressView() }
            if openFailed {
                Text(controller.isTestFlight ? "Open TestFlight to install the update." : "Open the App Store and search for Next PATCO Train.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(24)
        .patcoBrandedPanel()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PATCOHomeBackground())
        .environment(\.colorScheme, .light)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View { ContentView() }
}
