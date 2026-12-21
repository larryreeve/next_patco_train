import AppIntents
import SwiftUI
import UIKit

final class StationMapOrientationDelegate: NSObject, UIApplicationDelegate {
    static var showingLotMap = false

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .phone && !Self.showingLotMap ? .portrait : .allButUpsideDown
    }

    static func restorePortrait() {
        showingLotMap = false
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes where scene.activationState == .foregroundActive {
            var controller = scene.keyWindow?.rootViewController
            while let presented = controller?.presentedViewController { controller = presented }
            controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        }
    }
}

@main
struct NextPATCOTrainApp: App {
    @UIApplicationDelegateAdaptor(StationMapOrientationDelegate.self) private var orientationDelegate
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
