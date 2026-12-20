import CoreLocation
import Foundation

/// A value snapshot: recomputing guidance never owns a GPS or network request.
struct HomeReachabilityPresentation {
    let isViewingToday: Bool
    let departures: [Departure]
    let sharedTrip: SharedTripState.Snapshot?
    let authorizationStatus: CLAuthorizationStatus
    let reachabilityLocation: CLLocation?
    let isUsingTemporaryStationRoute: Bool
    let drivingEstimateInFlight: Bool
    let driveTimeEstimate: TravelTimeEstimate?
    let walkingTimeEstimate: TravelTimeEstimate?

    // Maps can finish before the shared snapshot is republished. Use that result
    // for the entire presentation, not just its heading, without extending its life.
    func guidanceTrip(at now: Date) -> SharedTripState.Snapshot? {
        guard let trip = sharedTrip, trip.guidance?.mode == .driving,
              LocationInteractionPolicy.isAuthorized(authorizationStatus),
              let departure = visibleDepartures(at: now).first,
              departure.origin.id == trip.origin.id, departure.destination.id == trip.destination.id,
              let location = [reachabilityLocation, trip.guidance?.location.location].compactMap({ $0 })
                .filter({ LocationGuidancePolicy.isUsable($0, maxAge: 180, now: now) })
                .max(by: { $0.timestamp < $1.timestamp }),
              let estimate = driveTimeEstimate,
              estimate.isValid(for: trip.origin, currentLocation: location, mode: .driving, now: now),
              trip.guidance?.hasFreshMapsEstimate(at: now) != true
                || estimate.fetchedAt > (trip.guidance?.estimateFetchedAt ?? .distantPast) else { return sharedTrip }
        var guidance = SharedTripState.Guidance(location: .init(latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude, horizontalAccuracy: location.horizontalAccuracy,
            timestamp: location.timestamp, speed: location.speed >= 0 ? location.speed : nil),
            mode: .driving, travelMinutes: estimate.minutes,
            estimateSource: "Maps estimate", estimateFetchedAt: estimate.fetchedAt,
            estimateExpiresAt: estimate.sharedEstimate.expirationDate(mode: .driving, currentLocation: location))
        guidance.corroborateStationaryPosition(with: trip.guidance)
        return .init(schema: trip.schema, routeRevision: trip.routeRevision, origin: trip.origin,
            destination: trip.destination, preparedAt: trip.preparedAt, departures: trip.departures,
            scheduleVersion: trip.scheduleVersion, scheduleExpired: trip.scheduleExpired,
            scheduleExpiresAt: trip.scheduleExpiresAt, specialSchedules: trip.specialSchedules,
            guidance: guidance, lastBroadcastAt: trip.lastBroadcastAt,
            specialScheduleRevision: trip.specialScheduleRevision)
    }

    var isAtDepartureStation: Bool {
        isAtDepartureStation(at: Date())
    }

    func isAtDepartureStation(at now: Date) -> Bool {
        guard let origin = visibleDepartures(at: now).first?.origin,
              let location = usableReachabilityLocation(at: now) else {
            return false
        }
        return LocationGuidancePolicy.isAtStation(location, station: origin.location, now: now)
    }

    var usableReachabilityLocation: CLLocation? {
        usableReachabilityLocation(at: Date())
    }

    func usableReachabilityLocation(at now: Date) -> CLLocation? {
        guard LocationInteractionPolicy.isAuthorized(authorizationStatus),
              let location = guidanceTrip(at: now)?.guidance?.location.location ?? (sharedTrip == nil ? reachabilityLocation : nil),
              LocationGuidancePolicy.isUsable(location, maxAge: 180, now: now) else { return nil }
        return location
    }

    var reachabilityGuidance: (title: String, detail: String?, systemImage: String)? {
        reachabilityGuidance(at: Date())
    }

    func visibleDepartures(at now: Date) -> [Departure] {
        EarlierDeparturesPolicy.visibleDepartures(departures, isViewingToday: isViewingToday, now: now)
    }

    // Display only: never feed a retained ETA into catchability or leave-by decisions.
    private func displayDriveMinutes(for origin: Station, at now: Date) -> Int? {
        guard LocationInteractionPolicy.isAuthorized(authorizationStatus),
              let fix = [reachabilityLocation, sharedTrip?.guidance?.location.location]
                .compactMap({ $0 }).filter({ LocationGuidancePolicy.isUsable($0, maxAge: 180, now: now) })
                .max(by: { $0.timestamp < $1.timestamp }),
              fix.distance(from: origin.location) <= StationTravelMode.reachabilityMaxDistanceMeters,
              !LocationGuidancePolicy.isAtStation(fix, station: origin.location, now: now) else { return nil }
        let cached = SharedTravelTimeEstimateCache.estimate(mode: .driving, origin: origin, currentLocation: fix, now: now)
        if let local = driveTimeEstimate,
           local.isValid(for: origin, currentLocation: fix, mode: .driving, now: now),
           local.fetchedAt > (cached?.fetchedAt ?? .distantPast) {
            return local.minutes
        }
        return cached?.minutes
    }

    func reachabilityGuidance(at now: Date) -> (title: String, detail: String?, systemImage: String)? {
        guard isViewingToday,
              let departure = visibleDepartures(at: now).first(where: { $0.departureDate >= now }) else {
            return nil
        }
        let origin = departure.origin

        // This explains the displayed route, not the latest GPS fix. Keep it
        // until the temporary route is restored, including underground gaps.
        if isUsingTemporaryStationRoute {
            return ("Showing departures from \(origin.name) to \(departure.destination.name) based on your location.", nil, "tram.fill")
        }
        if isAtDepartureStation(at: now) { return nil }

        if currentReachabilityMode(at: now) == .driving {
            if let minutes = displayDriveMinutes(for: origin, at: now) {
                let station = origin.name.replacingOccurrences(of: " and ", with: " & ")
                let time = PATCOClock.timeText(now.addingTimeInterval(Double(minutes) * 60))
                return ("Leave now · Arrive at \(station) at \(time)", nil, "car.fill")
            }
            if guidanceTrip(at: now)?.guidance?.hasFreshMapsEstimate(at: now) != true {
                return (drivingEstimateInFlight ? "Updating drive time…" : "Drive time unavailable", nil, "car.fill")
            }
        }

        guard let status = reachabilityStatus(for: departure, enforceOneHourLimit: false, at: now) else {
            return nil
        }
        let compactOriginName = origin.name.replacingOccurrences(of: " and ", with: " & ")
        guard let arrivalSummary = status.stationArrivalSummary(at: compactOriginName) else {
            return nil
        }
        let systemImage = arrivalSummary.mode == .driving ? "car.fill" : "figure.walk"
        let cachedRoute = usableReachabilityLocation(at: now).flatMap {
            SharedTravelTimeEstimateCache.estimate(mode: arrivalSummary.mode == .walking ? .walking : .driving,
                                                   origin: origin, currentLocation: $0)
        } != nil
        let hasRoute = guidanceTrip(at: now)?.guidance.map { $0.hasFreshMapsEstimate(at: now) } ?? cachedRoute
        let title = "Leave now · Arrive at \(compactOriginName) at \(arrivalSummary.arrivalTime)"
        return (title, hasRoute ? nil : "Straight-line estimate", systemImage)
    }

    var currentReachabilityMode: StationTravelMode? {
        currentReachabilityMode(at: Date())
    }

    func currentReachabilityMode(at now: Date) -> StationTravelMode? {
        let departures = visibleDepartures(at: now)
        if isViewingToday, let sharedTrip = guidanceTrip(at: now) {
            guard !isAtDepartureStation(at: now), usableReachabilityLocation(at: now) != nil,
                  let mode = sharedTrip.guidance?.mode else { return nil }
            return StationTravelMode(mode)
        }
        guard isViewingToday,
              let currentLocation = usableReachabilityLocation(at: now),
              let firstDeparture = departures.first(where: { $0.departureDate >= now }) else {
            return nil
        }

        guard !isAtDepartureStation(at: now) else { return nil }

        return localGuidance(for: firstDeparture, location: currentLocation, at: now)?.mode.map(StationTravelMode.init)
    }

    private func localGuidance(for departure: Departure, location: CLLocation, at now: Date) -> SharedTripState.Guidance? {
        .resolve(origin: departure.origin, departureDate: departure.departureDate, location: location, now: now,
                 walking: walkingTimeEstimate?.sharedEstimate, driving: driveTimeEstimate?.sharedEstimate)
    }

    func decision(at now: Date, schedule: SpecialScheduleSnapshot) -> SharedTripState.Decision? {
        guard LocationInteractionPolicy.isAuthorized(authorizationStatus) else { return nil }
        if let trip = guidanceTrip(at: now) {
            return trip.decision(schedule: schedule)
        }
        guard let location = reachabilityLocation,
              let first = departures.first(where: { $0.departureDate >= now && !$0.isRemovedBySpecialSchedule }),
              let guidance = localGuidance(for: first, location: location, at: now) else { return nil }
        return .init(origin: first.origin, destination: first.destination, guidance: guidance,
                     schedule: schedule, allowRetainedEstimate: false)
    }

    var reachabilityUnavailableMessage: String? {
        reachabilityUnavailableMessage(at: Date())
    }

    func reachabilityUnavailableMessage(at now: Date) -> String? {
        guard isViewingToday, usableReachabilityLocation(at: now) == nil else { return nil }

        switch authorizationStatus {
        case .denied, .restricted: return "Location is off"
        case .notDetermined: return "Use location for leave-by times"
        default: return "Time to station unavailable"
        }
    }

    func locationNotice(at now: Date) -> String? {
        guard let message = reachabilityUnavailableMessage(at: now) else { return nil }
        switch authorizationStatus {
        case .denied, .restricted:
            return "\(message). Leave-by times are unavailable."
        case .notDetermined:
            return message
        default:
            return "Current location unavailable. Can’t estimate when to leave."
        }
    }

    var reachabilityLocationActionTitle: String {
        switch authorizationStatus {
        case .denied, .restricted:
            return "Open Settings"
        case .notDetermined:
            return "Estimate when to leave"
        default:
            return "Refresh Location"
        }
    }

    func catchStatus(for departure: Departure, at date: Date = Date()) -> TrainCatchStatus? {
        guard !departure.isRemovedBySpecialSchedule else { return nil }
        guard isViewingToday else { return nil }
        return reachabilityStatus(for: departure, enforceOneHourLimit: false, at: date)
    }

    func listCatchStatus(for departure: Departure, at date: Date) -> TrainCatchStatus? {
        guard isViewingToday else { return nil }
        return decision(at: date, schedule: SharedSpecialScheduleCache.snapshot())?.listCatchStatus(for: departure, at: date)
    }

    func reachabilityStatus(for departure: Departure, enforceOneHourLimit: Bool, at now: Date = Date()) -> TrainCatchStatus? {
        decision(at: now, schedule: SharedSpecialScheduleCache.snapshot())?
            .catchResult(for: departure, at: now, enforceOneHourLimit: enforceOneHourLimit)?.appStatus
    }
}

extension SharedTripState.Decision {
    func listCatchStatus(for departure: Departure, at date: Date) -> TrainCatchStatus? {
        guard let result = catchResult(for: departure, at: date), result.status != .atStation else { return nil }
        return result.appStatus
    }
}

private extension SharedTripState.CatchResult {
    var appStatus: TrainCatchStatus? {
        if status == .atStation { return .atStation }
        guard let mode else { return nil }
        let travelMode = StationTravelMode(mode)
        switch status {
        case .atStation: return .atStation
        case .comfortable: return .comfortable(travelMinutes: travelMinutes, mode: travelMode, arrivalAtStationDate: arrivalAtStation, leaveByDate: leaveBy)
        case .tight: return .tight(travelMinutes: travelMinutes, mode: travelMode, arrivalAtStationDate: arrivalAtStation, leaveByDate: leaveBy)
        case .probablyMissed: return .probablyMissed(travelMinutes: travelMinutes, mode: travelMode, arrivalAtStationDate: arrivalAtStation, leaveByDate: leaveBy)
        case .tooLate: return .tooLate(travelMinutes: travelMinutes, mode: travelMode, arrivalAtStationDate: arrivalAtStation, leaveByDate: leaveBy)
        }
    }
}
