import Foundation

/// Commits journey state before running platform effects. Dependencies are supplied by the app.
@MainActor
struct TrackingActions {
    var current: () async -> SharedRouteCoordinator.Route?
    var cancelJourney: (String) async -> SharedRouteCoordinator.Route?
    var confirmArrival: (String, String, Int) async -> SharedRouteCoordinator.Route?
    var synchronize: () async -> Void
    var stopLocation: (Bool) -> Void
    var endActivity: (String) async -> Void
    var changed: () -> Void

    func cancel(key: String, keepingDisplay: Bool = false) async -> Bool {
        guard let route = await cancelJourney(key), route.journey?.key == key,
              route.journey?.state == .cancelled else { return false }
        await synchronize()
        stopLocation(true)
        changed()
        if !keepingDisplay { await endActivity(key) }
        return true
    }

    func arrive(originId: String, destinationId: String) async -> SharedRouteCoordinator.Route? {
        guard let old = await current(),
              let route = await confirmArrival(originId, destinationId, old.revision),
              route.revision == old.revision + 1, route.event == .confirmedArrival,
              route.originId == destinationId, route.destinationId == originId else { return nil }
        await synchronize()
        stopLocation(false)
        return route
    }
}

/// Replacement must be accepted before an existing platform display is removed.
@MainActor
enum TrackingDisplayReplacement {
    static func replace<Display>(previous: [Display], request: () throws -> Display,
                                 accept: (Display) async -> Bool,
                                 end: @MainActor (Display) async -> Void) async throws -> Display? {
        let replacement = try request()
        guard await accept(replacement) else {
            await end(replacement)
            return nil
        }
        for display in previous { await end(display) }
        return replacement
    }
}
