import ActivityKit
import CoreLocation
import MapKit
import SwiftUI
import WidgetKit
import AppIntents

enum SharedRouteDefaults {
    private static let suiteName = "group.com.rhome.patconext"
    private static let originKey = "defaultOriginStationId"
    private static let destinationKey = "defaultDestinationStationId"
    private static let temporaryOriginKey = "temporaryOriginStationId"
    private static let temporaryDestinationKey = "temporaryDestinationStationId"
    private static let temporarySavedAtKey = "temporaryRouteSavedAt"
    private static let journeyDestinationKey = "journeyDestinationStationId"
    private static let journeyDirectionSavedAtKey = "journeyDirectionSavedAt"
    private static let homeWidgetOriginKey = "homeWidgetOriginStationId"
    private static let homeWidgetDestinationKey = "homeWidgetDestinationStationId"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    static func savedRoute() -> (originId: Station.ID, destinationId: Station.ID)? {
        guard let originId = defaults.string(forKey: originKey),
              let destinationId = defaults.string(forKey: destinationKey),
              originId != destinationId else {
            return nil
        }

        return (originId, destinationId)
    }

    static func temporaryRoute(maxAge: TimeInterval = 12 * 60 * 60) -> (originId: Station.ID, destinationId: Station.ID)? {
        guard let originId = defaults.string(forKey: temporaryOriginKey),
              let destinationId = defaults.string(forKey: temporaryDestinationKey),
              let savedAt = defaults.object(forKey: temporarySavedAtKey) as? Date,
              Date().timeIntervalSince(savedAt) <= maxAge,
              originId != destinationId else {
            return nil
        }

        return (originId, destinationId)
    }

    static func journeyDestinationId(maxAge: TimeInterval = 4 * 60 * 60) -> Station.ID? {
        guard let destinationId = defaults.string(forKey: journeyDestinationKey),
              let savedAt = defaults.object(forKey: journeyDirectionSavedAtKey) as? Date,
              Date().timeIntervalSince(savedAt) <= maxAge else {
            return nil
        }
        return destinationId
    }

    static func recordHomeWidgetRoute(originId: Station.ID?, destinationId: Station.ID?) -> Bool {
        guard let originId, let destinationId else { return false }

        let changed = defaults.string(forKey: homeWidgetOriginKey) != originId
            || defaults.string(forKey: homeWidgetDestinationKey) != destinationId
        if changed {
            defaults.set(originId, forKey: homeWidgetOriginKey)
            defaults.set(destinationId, forKey: homeWidgetDestinationKey)
        }
        return changed
    }

}

enum WidgetRefreshState {
    private static let suiteName = "group.com.rhome.patconext"
    private static let locationFailureAtKey = "widgetLocationRefreshFailedAt"
    private static let actionCompletedAtKey = "widgetActionCompletedAt"
    private static let failureVisibility: TimeInterval = 2 * 60

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    private static let scheduleFeedbackKey = "widgetScheduleFeedback"

    static func beginManualRefresh(_ id: UUID) {
        defaults.set(id.uuidString, forKey: "widgetManualRefreshID")
        defaults.removeObject(forKey: scheduleFeedbackKey)
    }

    static var latestRefreshID: String? { defaults.string(forKey: "widgetManualRefreshID") }

    static func isLatestRefresh(_ id: UUID) -> Bool {
        latestRefreshID == id.uuidString
    }

    static func recordManualFix(_ date: Date, id: UUID) {
        guard isLatestRefresh(id) else { return }
        defaults.set(["date": date, "id": id.uuidString], forKey: "widgetManualFix")
    }

    static var manualFix: Date? {
        guard guidanceAllowed, let fix = defaults.dictionary(forKey: "widgetManualFix"),
              let id = fix["id"] as? String, id == defaults.string(forKey: "widgetManualRefreshID"),
              let date = fix["date"] as? Date,
              (0..<failureVisibility).contains(Date().timeIntervalSince(date)) else { return nil }
        return date
    }

    static func queueScheduleCheck(_ id: UUID) {
        defaults.set(["id": id.uuidString, "date": Date()], forKey: "widgetPendingScheduleCheck")
    }

    static func pendingScheduleCheck() -> UUID? {
        guard let request = defaults.dictionary(forKey: "widgetPendingScheduleCheck"),
              let value = request["id"] as? String, let id = UUID(uuidString: value),
              isLatestRefresh(id), defaults.dictionary(forKey: scheduleFeedbackKey)?["id"] as? String != value,
              defaults.string(forKey: "widgetSubmittedScheduleCheck") != value,
              let date = request["date"] as? Date,
              (0...180).contains(Date().timeIntervalSince(date)) else { return nil }
        return id
    }

    static func submittedScheduleCheck(_ id: UUID) {
        if isLatestRefresh(id) { defaults.set(id.uuidString, forKey: "widgetSubmittedScheduleCheck") }
    }

    static func recordScheduleRefresh(succeeded: Bool, id: UUID) {
        guard isLatestRefresh(id) else { return }
        defaults.set(["date": Date(), "succeeded": succeeded, "id": id.uuidString], forKey: scheduleFeedbackKey)
    }

    static var scheduleFeedback: (succeeded: Bool, expiresAt: Date)? {
        guard let result = defaults.dictionary(forKey: scheduleFeedbackKey),
              let id = result["id"] as? String, id == latestRefreshID,
              let date = result["date"] as? Date, let succeeded = result["succeeded"] as? Bool,
              (0..<failureVisibility).contains(Date().timeIntervalSince(date)) else { return nil }
        return (succeeded, date.addingTimeInterval(failureVisibility))
    }

    static func actionCompleted() {
        defaults.set(Date(), forKey: actionCompletedAtKey)
    }

    static var actionCompletedAt: Date? {
        defaults.object(forKey: actionCompletedAtKey) as? Date
    }

    // Interactive reloads must not block on another GPS or network request.
    // The shared snapshot still enforces route revision and location freshness.
    static var recentActionTrip: SharedTripState.Snapshot? {
        if WidgetActionProgress.current() != nil { return SharedTripState.current() }
        guard let completedAt = actionCompletedAt,
              (0...30).contains(Date().timeIntervalSince(completedAt)) else { return nil }
        return SharedTripState.current()
    }

    static var authorizedCachedLocation: CLLocation? {
        cachedLocation(allowed: guidanceAllowed)
    }

    static func cachedLocation(allowed: Bool) -> CLLocation? {
        guard allowed else { return nil }
        return SharedCurrentLocationCache.location(maxAge: 15 * 60)
    }

    static var guidanceAllowed: Bool {
        guard WidgetReachabilitySettings.isEnabled else { return false }
        let status = CLLocationManager().authorizationStatus
        return status == .authorizedAlways || status == .authorizedWhenInUse
    }

    static func recordLocationOutcome(available: Bool) {
        if available {
            defaults.removeObject(forKey: locationFailureAtKey)
        } else {
            defaults.set(Date(), forKey: locationFailureAtKey)
        }
    }

    static var hasRecentLocationFailure: Bool {
        guard let failedAt = defaults.object(forKey: locationFailureAtKey) as? Date,
              Date().timeIntervalSince(failedAt) < failureVisibility else {
            defaults.removeObject(forKey: locationFailureAtKey)
            return false
        }
        return true
    }
}
