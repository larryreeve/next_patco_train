import AppIntents
import SwiftUI

@main
struct NextPATCOTrainApp: App {
    init() {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-storeScreenshots") { return }
        if ProcessInfo.processInfo.arguments.contains("-arrivalScreenPreview") { return }
        if ProcessInfo.processInfo.arguments.contains("-scheduleWarningPreview") { return }
        #endif
        SharedSpecialScheduleCache.appScheduleReload = { WidgetReloadCoordinator.shared.sendReload($0, batch: true) }
        PATCOAppShortcuts.updateAppShortcutParameters()
        DestinationRegionMonitor.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-scheduleWarningPreview") {
                ScheduleWarningPreview()
            } else if ProcessInfo.processInfo.arguments.contains("-storeScreenshots") {
                StoreScreenshotScreen()
            } else if ProcessInfo.processInfo.arguments.contains("-arrivalScreenPreview") {
                ArrivalScreenPreview.screen
            } else {
                ContentView()
            }
            #else
            ContentView()
            #endif
        }
    }
}
