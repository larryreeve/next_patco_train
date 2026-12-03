import Foundation

/// The transaction boundary for a journey. App effects and progress use the same instance.
@MainActor
struct JourneyRouteStore {
    var current: () async -> SharedRouteCoordinator.Route?
    var begin: (JourneyProgressSession, Int, Date, Bool) async -> SharedRouteCoordinator.Route?
    var save: (TripLocationProgress, String, Date) async -> SharedRouteCoordinator.Route?
    var expire: (Date) async -> SharedRouteCoordinator.Route?
    var cancel: (String) async -> SharedRouteCoordinator.Route?
    var arrive: (String, String, Int) async -> SharedRouteCoordinator.Route?

    static func live(directory: URL? = nil) -> Self {
        Self(current: { await SharedStorageExecutor.run { SharedRouteCoordinator.current(directory: directory) } },
             begin: { session, revision, now, restart in
                 await SharedStorageExecutor.run {
                     SharedRouteCoordinator.beginJourney(session, expectedRevision: revision, now: now,
                         directory: directory, explicitRestart: restart)
                 }
             },
             save: { progress, key, now in
                 await SharedStorageExecutor.run { SharedRouteCoordinator.saveJourneyProgress(progress, key: key, now: now, directory: directory) }
             },
             expire: { now in await SharedStorageExecutor.run { SharedRouteCoordinator.expireJourney(now: now, directory: directory) } },
             cancel: { key in await SharedStorageExecutor.run { SharedRouteCoordinator.cancelJourney(key: key, directory: directory) } },
             arrive: { origin, destination, revision in
                 await SharedStorageExecutor.run { SharedRouteCoordinator.confirmTripArrival(originId: origin, destinationId: destination,
                          expectedRevision: revision, directory: directory) }
             })
    }
}
