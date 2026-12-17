import CoreLocation
import Foundation

struct TripDetailStop: Identifiable {
    let station: Station
    let stopTime: StopTime
    var id: String { "\(station.id)-\(stopTime.sequence)" }
}

/// A read-only snapshot shared by the summary, map and stop list.
struct TripDetailPresentation {
    let departure: Departure
    let stops: [TripDetailStop]
    let session: JourneyProgressSession?
    let tripKey: String?
    let progress: TripLocationProgress
    var bluetoothDetectedStations: Set<String> = []
    var bluetoothArrivalDates: [String: Date] = [:]

    func bluetoothPassageText(for stop: TripDetailStop) -> String? {
        guard hasTripProgress else { return nil }
        if let date = bluetoothArrivalDates[stop.station.name] {
            return "Near station at \(PATCOClock.timeText(date))"
        }
        return nil
    }

    func canTrack(at date: Date) -> Bool {
        !departure.isRemovedBySpecialSchedule
            && !ScheduledTripExpiration.hasExpired(arrivalDate: departure.arrivalDate, now: date)
    }

    enum TravelAdvice {
        case hidden
        case unavailable
        case available(TrainCatchStatus)
    }

    func travelAdvice(at date: Date, catchStatus: TrainCatchStatus?) -> TravelAdvice {
        guard date < departure.departureDate else { return .hidden }
        guard let catchStatus else { return .unavailable }
        return .available(catchStatus)
    }

    func destinationEstimate(at date: Date) -> TripLocationProgress.ArrivalEstimate? {
        guard hasTripProgress, session?.isActive(at: date) == true,
            !departure.isRemovedBySpecialSchedule
        else { return nil }
        var scheduled: [Station.ID: Date] = [:]
        for stop in stops {
            scheduled[stop.station.id] = PATCOScheduleStore.scheduleDate(
                serviceDate: departure.serviceDate,
                timeString: stop.stopTime.arrival, isSpecialSchedule: departure.isSpecialSchedule,
                clockOccurrence: stop.stopTime.clockOccurrence)
        }
        scheduled[departure.origin.id] = departure.departureDate
        scheduled[departure.destination.id] = departure.arrivalDate
        return progress.arrivalEstimate(
            stations: stops.map(\.station), scheduled: scheduled,
            geometry: PATCOTrackGeometry.bundled, now: date)
            ?? undergroundProjection(at: date).flatMap { $0.arrival.date >= date ? $0.arrival : nil }
    }

    func hasDepartureMismatch(at date: Date) -> Bool {
        guard hasTripProgress, session?.isActive(at: date) == true else { return false }
        // Passage before a selected stop's time can reveal a later selected train,
        // even when tracking began before that train's scheduled departure.
        guard let observed = progress.positionAt else { return false }
        return stops.dropFirst().contains { stop in
            guard detectedStationIds.contains(stop.station.id),
                  let planned = PATCOScheduleStore.scheduleDate(serviceDate: departure.serviceDate,
                    timeString: stop.stopTime.arrival, isSpecialSchedule: departure.isSpecialSchedule,
                    clockOccurrence: stop.stopTime.clockOccurrence) else { return false }
            return planned.timeIntervalSince(observed) >= 5 * 60
        }
    }

    func undergroundProjection(at date: Date) -> TripLocationProgress.UndergroundProjection? {
        guard hasTripProgress, session?.isActive(at: date) == true,
              date >= departure.departureDate, !departure.isRemovedBySpecialSchedule else { return nil }
        var scheduled: [Station.ID: Date] = [:]
        for stop in stops {
            scheduled[stop.station.id] = PATCOScheduleStore.scheduleDate(
                serviceDate: departure.serviceDate, timeString: stop.stopTime.arrival,
                isSpecialSchedule: departure.isSpecialSchedule, clockOccurrence: stop.stopTime.clockOccurrence)
        }
        scheduled[departure.origin.id] = departure.departureDate
        scheduled[departure.destination.id] = departure.arrivalDate
        return progress.undergroundProjection(stations: stops.map(\.station), scheduled: scheduled, now: date)
    }

    func displayedPassedStationIds(at date: Date) -> Set<String> {
        let passed = completedStationIds
        guard hasTripProgress, !departure.isRemovedBySpecialSchedule,
              !bluetoothArrivalDates.isEmpty else { return passed }
        let inferred = BluetoothStationTestPolicy.bracketedStops(
            route: stops.map { $0.station.name }, sightings: bluetoothArrivalDates,
            departure: departure.departureDate, now: date)
        return passed.union(stops.filter { inferred.contains($0.station.name) }.map { $0.station.id })
    }

    func showsEstimatedProgress(at date: Date) -> Bool {
        estimatedStation(at: date) != nil || undergroundProjection(at: date) != nil || scheduledStops.contains {
            displayedPassedStationIds(at: date).contains($0.station.id)
                && !detectedStationIds.contains($0.station.id)
        }
    }

    func displayedMapPosition(at date: Date = Date()) -> TripLocationProgress.MapPosition? {
        guard hasTripProgress else { return nil }
        return progress.mapPosition(stations: stops.map(\.station), geometry: PATCOTrackGeometry.bundled, now: date)
    }

    func trackingStatusText(at date: Date) -> String? {
        guard hasTripProgress, session?.isActive(at: date) == true,
              date >= departure.departureDate, !departure.isRemovedBySpecialSchedule else { return nil }
        if destinationEstimate(at: date) == nil { return "Location unavailable · Showing scheduled arrival" }
        return showsEstimatedProgress(at: date) || !progressIsCurrent(at: date) ? "Progress estimated" : nil
    }

    func stationListLocationStatus(at date: Date) -> String? {
        guard hasTripProgress, session?.isActive(at: date) == true,
              date >= departure.departureDate, !departure.isRemovedBySpecialSchedule,
              displayedMapPosition(at: date)?.isFreshGPS != true else { return nil }
        if let station = progress.arrivalAnchorStationId,
           detectedStationIds.contains(station), let observed = progress.arrivalAnchorAt,
           (0...TripArrivalEstimatePolicy.gpsMaximumAge).contains(date.timeIntervalSince(observed)) {
            return nil
        }
        if destinationEstimate(at: date) != nil || showsEstimatedProgress(at: date) {
            return "Location unavailable · Progress estimated"
        }
        return "Location unavailable · Showing scheduled times"
    }

    func progressIsCurrent(at date: Date) -> Bool {
        guard hasTripProgress else { return false }
        if progress.mapPosition(
            stations: stops.map(\.station),
            geometry: PATCOTrackGeometry.bundled, now: date)?.isFreshGPS == true
        {
            return true
        }
        return progress.arrivalAnchorAt.map {
            (0...TripArrivalEstimatePolicy.stationAnchorMaximumAge).contains(date.timeIntervalSince($0))
        } ?? false
    }

    var hasTripProgress: Bool {
        guard let session = session,
            session.key == tripKey,
            let url = URL(string: session.deepLink),
            let link = DepartureDeepLink(url: url)
        else { return false }
        return link.originId == departure.origin.id && link.destinationId == departure.destination.id
            && link.departureDate == departure.departureDate
    }

    var detectedStationIds: Set<String> {
        hasTripProgress ? progress.detectedStationIds : []
    }

    var completedStationIds: Set<String> {
        hasTripProgress ? progress.completedStationIds(along: stops.map(\.station)) : []
    }

    func isUnderway(at date: Date) -> Bool {
        guard hasTripProgress, session?.isActive(at: date) == true,
              !departure.isRemovedBySpecialSchedule else { return false }
        if let exit = progress.observedDepartureTimes?[departure.origin.id], exit <= date { return true }
        if progress.inferredStationIds?.contains(departure.origin.id) == true { return true }
        return scheduledStops.contains {
            completedStationIds.contains($0.station.id) || hasBluetoothSighting(for: $0, at: date)
        }
    }

    func isWaitingForDeparture(at date: Date) -> Bool {
        hasTripProgress && session?.isActive(at: date) == true && date >= departure.departureDate
            && !departure.isRemovedBySpecialSchedule && !isUnderway(at: date)
    }

    var scheduledStops: [TripDetailStop] {
        Array(stops.dropFirst())
    }

    struct TimelineStation: Identifiable {
        let station: Station
        let scheduledStop: TripDetailStop?
        var id: Station.ID { station.id }
    }

    func timelineStations(on line: [Station]) -> [TimelineStation] {
        let scheduled = scheduledStops.map { TimelineStation(station: $0.station, scheduledStop: $0) }
        guard departure.isSpecialSchedule, !departure.isRemovedBySpecialSchedule,
              let origin = line.firstIndex(where: { $0.id == departure.origin.id }),
              let destination = line.firstIndex(where: { $0.id == departure.destination.id }),
              origin != destination else { return scheduled }

        let segment = line[min(origin, destination)...max(origin, destination)]
        let ordered = origin < destination ? Array(segment) : Array(segment.reversed())
        let route = ordered.dropFirst()
        guard route.filter({ station in scheduled.contains { $0.id == station.id } }).map(\.id)
                == scheduled.map(\.id), scheduled.last?.id == departure.destination.id
        else { return scheduled }
        return route.map { station in
            TimelineStation(station: station, scheduledStop: scheduled.first { $0.id == station.id }?.scheduledStop)
        }
    }

    func estimatedStation(at date: Date) -> Station? {
        guard hasTripProgress, session?.isActive(at: date) == true,
              date >= departure.departureDate, !departure.isRemovedBySpecialSchedule else { return nil }
        return progress.estimatedNearbyStation(stations: stops.map(\.station), now: date)
    }

    func arrivalUnavailableText(at date: Date) -> String? {
        guard hasTripProgress, session?.isActive(at: date) == true,
              date >= departure.departureDate, !departure.isRemovedBySpecialSchedule,
              destinationEstimate(at: date) == nil else { return nil }
        return "ETA unavailable · Waiting for location"
    }

    func nextStop(at date: Date) -> TripDetailStop? {
        guard date >= departure.departureDate, hasTripProgress,
            session?.isActive(at: date) == true,
            !departure.isRemovedBySpecialSchedule,
            let index = stops.lastIndex(where: {
                displayedPassedStationIds(at: date).contains($0.station.id)
                    || hasBluetoothSighting(for: $0, at: date)
            }),
            index + 1 < stops.count
        else { return nil }
        return stops[index + 1]
    }

    private func hasBluetoothSighting(for stop: TripDetailStop, at date: Date) -> Bool {
        guard let sighting = bluetoothArrivalDates[stop.station.name] else { return false }
        return sighting >= departure.departureDate && sighting <= date
    }

    func nextStopSummaryLabel(at date: Date) -> String? {
        guard let next = nextStop(at: date),
              let index = stops.firstIndex(where: { $0.id == next.id }), index > 0 else { return nil }
        let preceding = stops[index - 1]
        if nextStopLabel(at: date) == "Next stop", detectedStationIds.contains(preceding.station.id) {
            return "Next stop"
        }
        return "Next expected stop"
    }

    var nextStopLabel: String {
        guard let last = stops.last(where: { completedStationIds.contains($0.station.id) }),
            detectedStationIds.contains(last.station.id)
        else { return "Next expected stop" }
        return "Next stop"
    }

    func nextStopLabel(at date: Date) -> String {
        progressIsCurrent(at: date) ? nextStopLabel : "Next expected stop"
    }

    func stopCountTitle(at now: Date) -> String {
        if hasTripProgress, session?.isActive(at: now) == true, now >= departure.departureDate {
            if !bluetoothDetectedStations.isEmpty { return "Stops" }
            let count = scheduledStops.filter { !displayedPassedStationIds(at: now).contains($0.station.id) }.count
            return count == 1 ? "1 stop remaining" : "\(count) stops remaining"
        }
        return scheduledStops.count == 1 ? "1 stop" : "\(scheduledStops.count) stops"
    }

    var departureTimeText: String {
        PATCOClock.timeText(departure.departureDate, relativeTo: departure.arrivalDate)
    }

    var arrivalTimeText: String {
        PATCOClock.timeText(departure.arrivalDate, relativeTo: departure.departureDate)
    }

    var rideTimeText: String {
        "\(departure.travelMinutes) min"
    }

    var stationPairText: String {
        "\(departure.origin.name) \u{2192} \(departure.destination.name)"
    }

    var adjustedFromText: String? {
        guard let adjustment = departure.scheduleAdjustment else { return nil }
        guard let originalDepartureDate = adjustment.originalDepartureDate else {
            return "Departure added by special schedule"
        }

        return "Adjusted from \(PATCOClock.timeText(originalDepartureDate))"
    }

    func departureDayText(at date: Date) -> String? {
        WidgetDepartureDay.label(for: departure.departureDate, relativeTo: date,
                                 timeZone: PATCOClock.calendar.timeZone)
    }

    func timeText(for stop: TripDetailStop, isFinalStop: Bool) -> String {
        let value = isFinalStop ? stop.stopTime.arrival : stop.stopTime.departure
        guard
            let date = PATCOScheduleStore.scheduleDate(
                serviceDate: departure.serviceDate, timeString: value,
                isSpecialSchedule: departure.isSpecialSchedule, clockOccurrence: stop.stopTime.clockOccurrence)
        else { return "Time unconfirmed" }
        return PATCOClock.timeText(date, relativeTo: departure.departureDate)
    }

    func observedDepartureText(for stop: TripDetailStop) -> String? {
        guard hasTripProgress, stop.station.id != departure.destination.id,
              detectedStationIds.contains(stop.station.id),
              let observed = progress.observedDepartureTimes?[stop.station.id] else { return nil }
        return "Observed departure \(PATCOClock.timeText(observed, relativeTo: departure.departureDate))"
    }

    func estimatedArrivalText(
        for stop: TripDetailStop,
        estimate: TripLocationProgress.ArrivalEstimate?, at date: Date
    ) -> String? {
        guard date >= departure.departureDate, hasTripProgress,
            session?.isActive(at: date) == true,
            !departure.isRemovedBySpecialSchedule
        else { return nil }
        guard let estimate,
            let scheduled = PATCOScheduleStore.scheduleDate(
                serviceDate: departure.serviceDate,
                timeString: stop.stopTime.arrival, isSpecialSchedule: departure.isSpecialSchedule,
                clockOccurrence: stop.stopTime.clockOccurrence),
            let arrival = estimate.arrival(at: scheduled, scheduledDestination: departure.arrivalDate, now: date)
        else { return nil }
        return "Est. arrival \(PATCOClock.timeText(arrival, relativeTo: departure.departureDate))"
    }
}
