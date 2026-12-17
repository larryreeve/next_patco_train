import CoreLocation
import Foundation

@MainActor
enum TripTrackingController {
    private static let commands = MainActorSerialActions()

    static func start(departure: Departure, stops: [TripDetailStop], locationProvider: LocationProvider,
                      tripProgress: TripProgressStore = .shared) async -> String? {
        await commands.run {
            await startNow(departure: departure, stops: stops, locationProvider: locationProvider, tripProgress: tripProgress)
        }
    }

    private static func startNow(departure: Departure, stops: [TripDetailStop], locationProvider: LocationProvider,
                                 tripProgress: TripProgressStore) async -> String? {
        let message = await PATCOLiveActivityStarter.start(departure: departure, stops: stops, trackingOnly: true, tripProgress: tripProgress)
        guard message == "Trip tracking started." else { return message }
        locationProvider.beginJourneyTracking(stations: stops.map(\.station), session: tripProgress.session)
        if LocationInteractionPolicy.isAuthorized(locationProvider.authorizationStatus) { locationProvider.requestLocation() }
        return nil
    }

    static func cancel(key: String, departure: Departure, locationProvider: LocationProvider,
                       tripProgress: TripProgressStore = .shared) async -> String? {
        await commands.run {
            let message = await cancelNow(key: key, locationProvider: locationProvider, tripProgress: tripProgress)
            if message == nil {
                DepartureReminders.shared.endTrip(departure: departure.departureDate, origin: departure.origin.name, destination: departure.destination.name)
            }
            return message
        }
    }

    private static func cancelNow(key: String, locationProvider: LocationProvider,
                                  tripProgress: TripProgressStore) async -> String? {
        guard await actions(locationProvider: locationProvider, tripProgress: tripProgress).cancel(key: key, keepingDisplay: true) else {
            return "Unable to stop this trip. Please try again."
        }
        return nil
    }

    static func confirmArrival(departure: Departure, locationProvider: LocationProvider,
                               tripProgress: TripProgressStore = .shared,
                               expectedJourneyKey: String? = nil) async -> SharedRouteCoordinator.Route? {
        await commands.run {
            if let expectedJourneyKey {
                guard let session = tripProgress.session, session.key == expectedJourneyKey,
                      session.isActive() else { return nil }
            }
            return await confirmArrivalNow(departure: departure, locationProvider: locationProvider, tripProgress: tripProgress)
        }
    }

    private static func confirmArrivalNow(departure: Departure, locationProvider: LocationProvider,
                                          tripProgress: TripProgressStore) async -> SharedRouteCoordinator.Route? {
        guard let result = await actions(locationProvider: locationProvider, tripProgress: tripProgress)
            .arrive(originId: departure.origin.id, destinationId: departure.destination.id) else { return nil }
        Task { await PATCOLiveActivityStarter.endActivities(arrivingAt: departure.destination.name, tripProgress: tripProgress) }
        DepartureReminders.shared.endTrip(departure: departure.departureDate, origin: departure.origin.name, destination: departure.destination.name)
        return result
    }

    private static func actions(locationProvider: LocationProvider, tripProgress: TripProgressStore) -> TrackingActions {
        TrackingActions(current: tripProgress.routes.current,
            cancelJourney: tripProgress.routes.cancel,
            confirmArrival: tripProgress.routes.arrive,
            synchronize: { await tripProgress.synchronize() },
            stopLocation: { locationProvider.endJourneyTracking(reloadWidgets: $0) },
            endActivity: { await PATCOLiveActivityStarter.endActivity(forJourneyKey: $0) },
            changed: { NotificationCenter.default.post(name: PATCOLiveActivityStarter.activityDidChangeNotification, object: nil) })
    }
}
