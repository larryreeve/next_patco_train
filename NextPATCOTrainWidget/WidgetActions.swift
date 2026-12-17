import ActivityKit
import CoreLocation
import MapKit
import SwiftUI
import WidgetKit
import AppIntents

private enum WidgetInteractiveRefresh {
    static func perform(progress: WidgetActionProgress.Ticket) async {
        let health = WidgetRefreshHealth(progress.kind == .refresh ? "Manual refresh" : "Mode change")
        defer { health.finish() }
        await WidgetRefreshHealth.$current.withValue(health) {
            await prepare(progress: progress)
        }
    }

    private static func prepare(progress: WidgetActionProgress.Ticket) async {
        // One bounded pass per tap. Leave time to publish before the action lease expires.
        func canContinue(reserving seconds: TimeInterval = 0) -> Bool {
            WidgetReachabilitySettings.isEnabled && !Task.isCancelled
                && progress.permitsWork(reserving: seconds)
                && WidgetActionProgress.current()?.id == progress.id
        }
        guard canContinue(reserving: 8) else { return }
        SharedWidgetDiagnostics.record("Widget refresh action started", detail: "Request \(progress.id); requesting location before publishing departures")
        let diagnosticRunID = SharedWidgetDiagnostics.beginWidgetRun(manual: true)
        defer { SharedWidgetDiagnostics.finishWidgetRun(diagnosticRunID, manual: true) }
        SharedCurrentLocationCache.requireFreshLocation()
        let location = await WidgetLocationProvider.currentLocation(
            manual: true,
            diagnosticRunID: diagnosticRunID
        )
        WidgetRefreshHealth.current?.update {
            $0.gps = location.map { LocationGuidancePolicy.isUsable($0) ? "Fresh" : "Insufficient accuracy" } ?? "Unavailable"
        }
        guard canContinue(reserving: 4) else { return }
        if progress.kind == .refresh {
            guard WidgetRefreshState.isLatestRefresh(progress.id),
                  let location, location.timestamp >= progress.startedAt.addingTimeInterval(-1),
                  LocationGuidancePolicy.isUsable(location, maxAge: 180) else {
                SharedWidgetDiagnostics.record("Widget refresh location unavailable", detail: "Request \(progress.id); no fresh fix")
                return
            }
            WidgetRefreshState.recordManualFix(location.timestamp, id: progress.id)
            // Leave recovery evidence before optional work in case the extension exits.
            if let revision = SharedRouteCoordinator.current()?.revision {
                WidgetActionProgress.requestTravelRefresh(progress, revision: revision,
                                                          locationTimestamp: location.timestamp)
            }
        }
        SharedWidgetDiagnostics.record("Widget refresh location returned",
            detail: "Request \(progress.id); preparing travel guidance with the local schedule")
        let store = PATCOScheduleStore()
        let calendar = PATCOClock.calendar
        let schedules = SharedSpecialScheduleCache.schedules(
            matching: SpecialScheduleSnapshot.window(Date(), calendar: calendar), calendar: calendar)
        store.applySpecialSchedules(schedules)
        SharedWidgetDiagnostics.record("Widget refresh timetable loaded",
            detail: "Request \(progress.id); \(schedules.count) saved special schedules")
        guard canContinue(reserving: 4), WidgetRefreshState.guidanceAllowed else { return }
        let provider = NextPATCOTrainWidgetProvider()
        let pending = SharedWidgetReachabilityState.pending()
        // Complete the rider's request before WidgetKit asks for its new timeline.
        // Do not make either the tap or its first render wait for a schedule download.
        let estimated = await provider.refreshTravelTimeEstimate(
            at: Date(), store: store, currentLocation: location, force: true, reloadWidgets: false,
            deadline: progress.startedAt.addingTimeInterval(20), ticket: progress)
        guard canContinue(), WidgetRefreshState.guidanceAllowed,
              let shared = provider.updateSharedTrip(store: store, location: location,
                  specialSchedules: schedules, reloadWidgets: false),
              canContinue(), shared.routeRevision == SharedRouteCoordinator.current()?.revision else { return }
        if let pending, let guidance = shared.guidance {
            SharedWidgetReachabilityState.completeIfReady(pending, originId: shared.origin.id,
                mode: guidance.mode, hasFreshEstimate: estimated && guidance.hasFreshMapsEstimate(at: Date()),
                isAtStation: LocationGuidancePolicy.isAtStation(guidance.location.location, station: shared.origin.location))
        }
        WidgetRefreshHealth.current?.update {
            $0.source = shared.guidance?.estimateSource
            $0.estimateTime = shared.guidance?.estimateFetchedAt
        }
        WidgetRefreshState.actionCompleted()
        SharedWidgetDiagnostics.record("Widget refresh guidance prepared",
            detail: "Request \(progress.id); revision \(shared.routeRevision); source \(shared.guidance?.estimateSource ?? "none"); Maps updated: \(estimated)")
    }
}

struct RefreshPATCOWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh trains"
    static let description = IntentDescription("Refreshes departures and estimates whether you can make the train.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        guard await InstalledWidgets.refresh().contains(.home) else { return .result() }
        WidgetPowerPolicy.interacted(fromWidget: true)
        SharedWidgetDiagnostics.record("Widget refresh received", detail: "Checking for active work")
        guard let progress = await WidgetActionProgress.beginRefresh() else {
            let reason = WidgetActionProgress.current().map {
                "Active \($0.kind.rawValue) for \(Int(Date().timeIntervalSince($0.startedAt))) sec"
            } ?? "Could not acquire shared storage or action just ended"
            SharedWidgetDiagnostics.record("Widget refresh not started", detail: reason)
            return .result()
        }
        let originalRevision = SharedRouteCoordinator.current()?.revision
        WidgetRefreshState.beginManualRefresh(progress.id)
        let completed = await WidgetRefreshDeadline.run {
            if WidgetRefreshState.guidanceAllowed {
                await WidgetInteractiveRefresh.perform(progress: progress)
            }
        }
        WidgetActionProgress.finish(progress)
        guard WidgetRefreshState.isLatestRefresh(progress.id) else { return .result() }
        WidgetRefreshState.queueScheduleCheck(progress.id)
        // Hand off to the system, without waiting for a listing or PDF response.
        await WidgetScheduleTransfers.shared.submit(manual: progress.id)
        // A location-only tap must not launch the Lock Screen's schedule and GPS work.
        if originalRevision != SharedRouteCoordinator.current()?.revision {
            InstalledWidgets.reload()
        } else {
            InstalledWidgets.reload(.home)
        }
        SharedWidgetDiagnostics.record("Widget refresh handed off",
            detail: "Request \(progress.id); action returned before deadline: \(completed); requested Home Screen update")
        return .result()
    }
}

struct RefreshPATCOLockScreenWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh scheduled departures"
    static let description = IntentDescription("Reloads the shared route and scheduled departures on the Lock Screen.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        guard await InstalledWidgets.refresh().contains(.lock) else { return .result() }
        WidgetPowerPolicy.interacted(fromWidget: true)
        guard WidgetReachabilitySettings.isEnabled else { return .result() }
        SharedWidgetDiagnostics.record("Lock Screen refresh action started", detail: "Reading committed route and cached schedule")
        await WidgetScheduleTransfers.shared.submit(force: true)
        _ = NextPATCOTrainWidgetProvider().updateSharedTrip(store: PATCOScheduleStore(),
            location: WidgetRefreshState.authorizedCachedLocation, reloadWidgets: false)
        WidgetRefreshState.actionCompleted()
        // WidgetKit reloads this widget automatically after the intent returns.
        LockScreenRefreshFeedback.recordCompletion()
        SharedWidgetDiagnostics.recordReloadRequest(action: "Lock Screen departure refresh",
            deliveryDescription: "Lock Screen automatic reload on intent completion")
        SharedWidgetDiagnostics.record("Lock Screen refresh action completed", detail: "Shared departures published; using automatic button reload without GPS or Maps")
        return .result()
    }
}

struct ReversePATCOWidgetRouteIntent: AppIntent {
    static let title: LocalizedStringResource = "Reverse route"
    static let description = IntentDescription("Swaps the departure and destination stations for both widgets.")
    static let openAppWhenRun = false

    @Parameter(title: "Displayed route revision")
    var expectedRevision: Int

    init() { expectedRevision = -1 }
    init(expectedRevision: Int) { self.expectedRevision = expectedRevision }

    func perform() async throws -> some IntentResult {
        guard await InstalledWidgets.refresh().contains(.home) else { return .result() }
        WidgetPowerPolicy.interacted(fromWidget: true)
        guard let progress = WidgetActionProgress.begin(.reverse) else { return .result() }
        WidgetRefreshHealth.recordActivity(.reversal)
        defer {
            WidgetActionProgress.finish(progress)
            SharedWidgetDiagnostics.recordReloadRequest(action: "Home Screen route reversal")
            InstalledWidgets.reload()
        }
        let startedAt = Date()
        SharedWidgetDiagnostics.record("Widget reversal action started", detail: "Reading committed route")
        guard let previous = SharedRouteCoordinator.current(), previous.revision == expectedRevision else {
            SharedWidgetDiagnostics.record("Widget reversal skipped", detail: "Displayed route already changed; refreshing controls")
            return .result()
        }
        let store = PATCOScheduleStore()
        if
           let route = SharedRouteCoordinator.reverse(expectedRevision: previous.revision,
                selectionLocation: SharedCurrentLocationCache.location(), stations: store.stations),
           route.revision != previous.revision {
            SharedJourneyTracking.end()
            SharedWidgetDiagnostics.record("Widget route reversed", detail: "Revision \(route.revision): \(route.originId) to \(route.destinationId)")
        }
        // Publish local departures first. The next provider pass handles travel guidance.
        let shared = SharedRouteCoordinator.current().flatMap { route in
            SharedTripState.update(store: store, routeRevision: route.revision,
                location: nil, locationAllowed: false, reuseLoadedStore: true)?.snapshot
        }
        if let shared {
            _ = SharedRouteDefaults.recordHomeWidgetRoute(originId: shared.origin.id,
                                                          destinationId: shared.destination.id)
        }
        WidgetRefreshState.actionCompleted()
        SharedWidgetDiagnostics.record("Widget reversal action completed",
            detail: "Local departures prepared in \(Int(Date().timeIntervalSince(startedAt) * 1000)) ms; travel guidance deferred; reload at action completion")
        return .result()
    }
}

struct TogglePATCOReachabilityModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch travel mode"
    static let description = IntentDescription("Switches between driving and walking estimates to the station.")
    static let openAppWhenRun = false

    @Parameter(title: "Origin station")
    var originId: String

    @Parameter(title: "Current mode")
    var currentMode: String

    init() {}

    init(originId: String, currentMode: SharedReachabilityModeStore.Mode) {
        self.originId = originId
        self.currentMode = currentMode.rawValue
    }

    func perform() async throws -> some IntentResult {
        guard await InstalledWidgets.refresh().contains(.home) else { return .result() }
        WidgetPowerPolicy.interacted(fromWidget: true)
        guard WidgetReachabilitySettings.isEnabled else { return .result() }
        guard let progress = WidgetActionProgress.begin(.mode) else { return .result() }
        defer {
            WidgetActionProgress.finish(progress)
            SharedWidgetDiagnostics.recordReloadRequest(action: "Home Screen travel mode change")
            InstalledWidgets.reload()
        }
        let mode: SharedReachabilityModeStore.Mode = currentMode == SharedReachabilityModeStore.Mode.driving.rawValue
            ? .walking
            : .driving
        SharedReachabilityModeStore.save(mode: mode, originId: originId, isManual: true)
        SharedWidgetReachabilityState.requireRefresh(originId: originId, mode: mode)
        _ = NextPATCOTrainWidgetProvider().updateSharedTrip(store: PATCOScheduleStore(),
                                                          location: SharedCurrentLocationCache.location(), reloadWidgets: false)
        WidgetRefreshState.actionCompleted()
        await WidgetInteractiveRefresh.perform(progress: progress)
        return .result()
    }
}
