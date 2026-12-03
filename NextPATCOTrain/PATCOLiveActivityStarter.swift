import ActivityKit
import Foundation

extension TripProgressStore {
    static let shared = TripProgressStore()

    private static func journey(key: String, attributes: PATCOTripActivityAttributes,
                                state: PATCOTripActivityAttributes.ContentState) -> JourneyProgressSession {
        JourneyProgressSession(key: key, deepLink: attributes.deepLinkURLString,
            originName: attributes.originName, destinationName: attributes.destinationName,
            departure: state.departureDate, arrival: state.arrivalDate,
            stops: state.stops.map { .init(name: $0.name, arrival: $0.arrivalDate) })
    }

    func begin(key: String, attributes: PATCOTripActivityAttributes,
               state: PATCOTripActivityAttributes.ContentState, explicitRestart: Bool = false) async {
        await begin(Self.journey(key: key, attributes: attributes, state: state), explicitRestart: explicitRestart)
    }
}

enum PATCOLiveActivityStarter {
    static let activityDidChangeNotification = Notification.Name("PATCOLiveActivityDidChange")
    @MainActor private static var expirationTasks: [String: Task<Void, Never>] = [:]

    @MainActor
    static func endActivity(forJourneyKey key: String) async {
        for activity in Activity<PATCOTripActivityAttributes>.activities where activity.id == key {
            cancelExpiration(id: key)
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    @MainActor
    private static func scheduleExpiration(id: String, deadline: Date, tripProgress: TripProgressStore = .shared) {
        guard expirationTasks[id] == nil else { return }
        expirationTasks[id] = Task {
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            } catch { return }
            expirationTasks[id] = nil
            await endExpiredActivities(tripProgress: tripProgress)
        }
    }

    @MainActor
    private static func cancelExpiration(id: String) {
        expirationTasks.removeValue(forKey: id)?.cancel()
    }

    @MainActor
    static func currentTripActivity(now: Date = Date()) -> Activity<PATCOTripActivityAttributes>? {
        Activity<PATCOTripActivityAttributes>.activities
            .filter {
                ($0.activityState == .active || $0.activityState == .stale)
                    && !ScheduledTripExpiration.hasExpired(arrivalDate: $0.content.state.arrivalDate, now: now)
                    && URL(string: $0.attributes.deepLinkURLString).flatMap(DepartureDeepLink.init(url:)) != nil
            }
            .max { $0.content.state.lastUpdated < $1.content.state.lastUpdated }
    }

    @MainActor
    static func hasCurrentTrip(to destinationName: String, now: Date = Date(),
                               tripProgress: TripProgressStore = .shared) -> Bool {
        if let session = tripProgress.session {
            return session.isActive(at: now) && session.destinationName == destinationName
                && session.departure <= now.addingTimeInterval(3600)
        }
        return false
    }

    @MainActor
    static func isShowing(departure: Departure) -> Bool {
        matchingActivity(for: departure) != nil
    }

    @MainActor
    static func stop(departure: Departure, tripProgress: TripProgressStore = .shared) async -> String {
        guard let activity = matchingActivity(for: departure) else {
            return "Not currently showing on Lock Screen."
        }

        await activity.end(nil, dismissalPolicy: .immediate)
        cancelExpiration(id: activity.id)
        NotificationCenter.default.post(name: activityDidChangeNotification, object: nil)
        return "Removed from Lock Screen."
    }

    @MainActor
    static func start(departure: Departure, stops: [TripDetailStop], trackingOnly: Bool = false,
                      tripProgress: TripProgressStore = .shared) async -> String {
        guard trackingOnly || ActivityAuthorizationInfo().areActivitiesEnabled else {
            return "Live Activities are disabled in Settings."
        }

        let scheduledStops = Array(stops.dropFirst())
        let attributes = PATCOTripActivityAttributes(
            routeTitle: "\(departure.origin.name) to \(departure.destination.name)",
            originName: departure.origin.name,
            destinationName: departure.destination.name,
            deepLinkURLString: deepLinkURL(for: departure).absoluteString
        )
        let activityStops = scheduledStops.compactMap { stop -> PATCOTripActivityAttributes.Stop? in
            guard let arrivalDate = stopDate(for: stop.stopTime, serviceDate: departure.serviceDate,
                                             isSpecialSchedule: departure.isSpecialSchedule) else { return nil }
            return PATCOTripActivityAttributes.Stop(
                name: stop.station.name,
                arrivalDate: arrivalDate
            )
        }
        let state = contentState(departure: departure, stops: activityStops)
        if trackingOnly {
            let key = UUID().uuidString
            await tripProgress.begin(key: key, attributes: attributes, state: state, explicitRestart: true)
            guard tripProgress.session?.key == key else { return "Unable to track this trip. Check the selected route and try again." }
            NotificationCenter.default.post(name: activityDidChangeNotification, object: nil)
            return "Trip tracking started."
        }
        let content = ActivityContent(
            state: state,
            staleDate: ScheduledDeparturePresentation.staleDate(departureDate: departure.departureDate,
                                                               arrivalDate: departure.arrivalDate)
        )

        do {
            let activity = try await TrackingDisplayReplacement.replace(
                previous: Activity<PATCOTripActivityAttributes>.activities.map(\.id),
                request: { try Activity<PATCOTripActivityAttributes>.request(attributes: attributes, content: content, pushType: nil).id },
                accept: { id in
                    scheduleExpiration(id: id, deadline: ScheduledTripExpiration.deadline(arrivalDate: departure.arrivalDate), tripProgress: tripProgress)
                    return true
                }, end: { id in
                    await endActivity(forJourneyKey: id)
                })
            guard activity != nil else {
                return "Unable to show this trip on the Lock Screen. Check the selected route and try again."
            }
            NotificationCenter.default.post(name: activityDidChangeNotification, object: nil)
            return "Showing on Lock Screen."
        } catch {
            return "Could not start Live Activity."
        }
    }

    @MainActor
    static func endExpiredActivities(now: Date = Date(), tripProgress: TripProgressStore = .shared) async {
        await tripProgress.synchronize()
        for activity in Activity<PATCOTripActivityAttributes>.activities {
            let dismissalDate = ScheduledTripExpiration.deadline(arrivalDate: activity.content.state.arrivalDate)
            let session = tripProgress.session
            let terminated = session?.deepLink == activity.attributes.deepLinkURLString && session?.completed == true
            if now >= dismissalDate || terminated {
                cancelExpiration(id: activity.id)
                await activity.end(nil, dismissalPolicy: .immediate)
                NotificationCenter.default.post(name: activityDidChangeNotification, object: nil)
            } else {
                let staleDate = ScheduledDeparturePresentation.staleDate(
                    departureDate: activity.content.state.departureDate,
                    arrivalDate: activity.content.state.arrivalDate, now: now)
                if activity.content.staleDate != staleDate {
                    await activity.update(ActivityContent(state: activity.content.state, staleDate: staleDate))
                }
                scheduleExpiration(id: activity.id, deadline: dismissalDate, tripProgress: tripProgress)
            }
        }
    }

    @MainActor
    static func endActivities(arrivingAt stationName: String, tripProgress: TripProgressStore = .shared) async {
        await tripProgress.complete(arrivingAt: stationName)
        for activity in Activity<PATCOTripActivityAttributes>.activities
        where activity.attributes.destinationName == stationName {
            cancelExpiration(id: activity.id)
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        NotificationCenter.default.post(name: activityDidChangeNotification, object: nil)
    }

    private static func matchingActivity(for departure: Departure) -> Activity<PATCOTripActivityAttributes>? {
        let deepLinkURLString = deepLinkURL(for: departure).absoluteString
        return Activity<PATCOTripActivityAttributes>.activities.first {
            $0.attributes.deepLinkURLString == deepLinkURLString
        }
    }

    private static func contentState(
        departure: Departure,
        stops: [PATCOTripActivityAttributes.Stop]
    ) -> PATCOTripActivityAttributes.ContentState {
        PATCOTripActivityAttributes.ContentState(
            departureDate: departure.departureDate,
            arrivalDate: departure.arrivalDate,
            stops: stops,
            statusTitle: nil,
            statusDetail: nil,
            lastUpdated: Date()
        )
    }

    private static func deepLinkURL(for departure: Departure) -> URL {
        var components = URLComponents()
        components.scheme = "patconext"
        components.host = "departure"
        components.queryItems = [
            URLQueryItem(name: "origin", value: departure.origin.id),
            URLQueryItem(name: "destination", value: departure.destination.id),
            URLQueryItem(name: "departure", value: String(departure.departureDate.timeIntervalSince1970))
        ]
        return components.url ?? URL(string: "patconext://departure")!
    }

    private static func stopDate(for stopTime: StopTime, serviceDate: Date, isSpecialSchedule: Bool) -> Date? {
        PATCOScheduleStore.scheduleDate(serviceDate: serviceDate, timeString: stopTime.arrival,
                                        isSpecialSchedule: isSpecialSchedule, clockOccurrence: stopTime.clockOccurrence)
    }
}
