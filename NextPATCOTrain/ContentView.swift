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
    private let foregroundLocationRefreshTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()
    private let alertRefreshTimer = Timer.publish(every: 120, on: .main, in: .common).autoconnect()
    private let specialScheduleRefreshTimer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    private var lifecycleContent: some View {
        AnyView(HomeScreenContent(model: model))
            .onAppear {
                model.scenePhase = scenePhase
                BluetoothStationObserver.shared.update(session: model.tripProgress.session, foreground: scenePhase == .active,
                    location: model.locationProvider.currentLocation)
                SharedWidgetDiagnostics.record("App opened", detail: "Main screen appeared")
                model.route.applyDefaultsIfNeeded()
                model.locationProvider.onLocationUpdate = { [weak screenModel = model] location in
                    screenModel?.handleLocationUpdate(location)
                }
                DestinationRegionMonitor.shared.onArrival = { [weak screenModel = model] in
                    guard let screenModel else { return }
                    screenModel.locationProvider.endJourneyTracking(reloadWidgets: false)
                    screenModel.refreshDepartures()
                }
                model.applyCachedSpecialSchedules()
                model.prepareLocationAccess()
                model.refreshDepartures()
                // onChange is not an initial-value callback. Recover existing widgets
                // even when this view first appears in an already-active scene.
                model.requestWidgetReload(reason: "Main screen opened", force: true)
                model.refreshForForeground()
            }
            .onReceive(refreshTimer) { _ in
                guard scenePhase == .active else { return }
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
            }
            .onReceive(foregroundLocationRefreshTimer) { _ in
                guard scenePhase == .active else { return }
                // Continuous updates already supply arrival fixes; request only when they have gone stale.
                if let location = model.locationProvider.currentLocation,
                   LocationGuidancePolicy.isUsable(location, maxAge: 15) { return }
                guard model.locationProvider.authorizationStatus == .authorizedAlways
                        || model.locationProvider.authorizationStatus == .authorizedWhenInUse else {
                    return
                }
                model.locationProvider.requestLocation(force: false)
            }
            .onReceive(alertRefreshTimer) { _ in
                guard scenePhase == .active else { return }
                model.alertProvider.refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: PATCOLiveActivityStarter.activityDidChangeNotification)) { _ in
                model.liveTripRevision += 1
            }
            .onReceive(specialScheduleRefreshTimer) { _ in
                guard scenePhase == .active else { return }
                if model.schedule.isViewingToday {
                    model.schedule.specialSchedules.refresh()
                } else {
                    Task { await model.checkFutureSpecialSchedule(for: model.schedule.selectedScheduleDate) }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                BluetoothStationObserver.shared.update(session: model.tripProgress.session, foreground: phase == .active,
                    location: model.locationProvider.currentLocation)
                model.handleScenePhaseChange(phase)
            }
            .onReceive(model.tripProgress.$session) { session in
                BluetoothStationObserver.shared.update(session: session, foreground: scenePhase == .active,
                    location: model.locationProvider.currentLocation)
            }
            .onChange(of: model.locationProvider.currentLocation) { _, location in
                BluetoothStationObserver.shared.update(session: model.tripProgress.session, foreground: scenePhase == .active,
                    location: location)
            }
            .onChange(of: model.schedule.store.stations) { _, _ in
                model.route.applyDefaultsIfNeeded()
                model.route.applyNearestStation(model.locationProvider.currentLocation)
                model.refreshDepartures()
            }
            .onChange(of: model.route.originId) { _, _ in
                model.showsEarlierDepartures = false
                model.refreshDepartures()
                model.resolvePendingDepartureDeepLink()
            }
            .onChange(of: model.route.destinationId) { _, _ in
                model.showsEarlierDepartures = false
                model.refreshDepartures()
                model.resolvePendingDepartureDeepLink()
            }
            .onChange(of: model.schedule.selectedScheduleDate) { _, _ in
                model.showsEarlierDepartures = false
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
            .onReceive(refreshTimer) { now in upgradeCheckTime = now }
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
            .alert("Enable Location?", isPresented: $model.isShowingLocationPermissionExplanation) {
                Button("Enable Location") {
                    model.hasSeenLocationPermissionExplanation = true
                    model.requestLocationAccess()
                }

                Button("Not Now", role: .cancel) {
                    model.hasSeenLocationPermissionExplanation = true
                }
            } message: {
                Text("Enable location to estimate which trains you can reach and identify when you’re at a PATCO station.")
            }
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
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("upgrade.update")
            Button("Check Again") { Task { await controller.check() } }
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View { ContentView() }
}
