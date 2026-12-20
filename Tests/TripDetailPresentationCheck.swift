#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import XCTest
import Foundation
import CoreLocation

struct TripDetailPresentationCheck {
    // Exercise a weekday inside the actual feed rather than a historical service date.
    static func weekday(in feed: PATCOFeed) throws -> Date {
        let calendar = PATCOClock.calendar
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyyMMdd"
        let start = try XCTUnwrap(formatter.date(from: feed.feed["feed_start_date"] ?? ""))
        return try XCTUnwrap(calendar.nextDate(after: start, matching: DateComponents(hour: 0, weekday: 4),
                                               matchingPolicy: .nextTime))
    }

    static func run() throws {
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let store = PATCOScheduleStore(feed: feed)
        let serviceDay = try weekday(in: feed)
        let day = try XCTUnwrap(PATCOClock.calendar.date(byAdding: .hour, value: 8, to: serviceDay))
        let ashland = store.stations.first { $0.name == "Ashland" }!
        let locust = store.stations.first { $0.name == "15/16th and Locust" }!
        let earlyMorning = try XCTUnwrap(PATCOClock.calendar.date(bySettingHour: 2, minute: 33, second: 0, of: serviceDay))
        let earlyDepartures = store.departures(from: ashland, to: locust, after: earlyMorning, limit: nil)
        let earlyTrain = try XCTUnwrap(earlyDepartures.first {
            PATCOClock.calendar.component(.hour, from: $0.departureDate) == 4
                && PATCOClock.calendar.component(.minute, from: $0.departureDate) == 32
        })
        XCTAssertEqual(earlyTrain.departureDate.timeIntervalSince(earlyMorning), 119 * 60)
        let earlyPresentation = TripDetailPresentation(departure: earlyTrain, stops: [],
            session: nil, tripKey: nil, progress: TripLocationProgress())
        XCTAssertNil(earlyPresentation.departureDayText(at: earlyMorning))
        let previousDay = PATCOClock.calendar.date(byAdding: .day, value: -1, to: earlyMorning)!
        let followingDay = PATCOClock.calendar.date(byAdding: .day, value: 1, to: earlyMorning)!
        XCTAssertEqual(earlyPresentation.departureDayText(at: previousDay), "Tomorrow")
        XCTAssertEqual(earlyPresentation.departureDayText(at: followingDay),
                       PATCOClock.formattedTime(serviceDay, format: "MMM d", timeZone: PATCOClock.calendar.timeZone))
        XCTAssertTrue(earlyPresentation.canTrack(at: earlyMorning))
        XCTAssertTrue(earlyPresentation.canTrack(at: earlyTrain.departureDate))
        let expiration = ScheduledTripExpiration.deadline(arrivalDate: earlyTrain.arrivalDate)
        XCTAssertTrue(earlyPresentation.canTrack(at: expiration.addingTimeInterval(-1)))
        XCTAssertFalse(earlyPresentation.canTrack(at: expiration))
        XCTAssertFalse(earlyPresentation.canTrack(at: expiration.addingTimeInterval(1)))
        if case .unavailable = earlyPresentation.travelAdvice(at: earlyMorning, catchStatus: nil) {} else {
            XCTFail("A missing estimate before departure must be explicit")
        }
        let leaveBy = earlyTrain.departureDate.addingTimeInterval(-26 * 60)
        let status = TrainCatchStatus.comfortable(travelMinutes: 23, mode: .driving,
            arrivalAtStationDate: earlyMorning.addingTimeInterval(23 * 60), leaveByDate: leaveBy)
        if case .available(let advice) = earlyPresentation.travelAdvice(at: earlyMorning, catchStatus: status) {
            XCTAssertEqual(advice.travelMinutes, 23)
            XCTAssertEqual(advice.stationArrivalTargetText(for: earlyTrain),
                "Arrive by \(PATCOClock.timeText(earlyTrain.departureDate.addingTimeInterval(-3 * 60))) to allow 3 minutes before the \(PATCOClock.timeText(earlyTrain.departureDate)) train.")
            XCTAssertEqual(advice.departureDeadlineTimes(for: earlyTrain)?.leaveBy, PATCOClock.timeText(leaveBy))
            XCTAssertEqual(advice.departureDeadlineTimes(for: earlyTrain)?.stationBy,
                           PATCOClock.timeText(earlyTrain.departureDate.addingTimeInterval(-3 * 60)))
        } else { XCTFail("A current estimate must be displayed") }
        for at in [earlyTrain.departureDate, earlyTrain.departureDate.addingTimeInterval(60)] {
            for candidate: TrainCatchStatus? in [nil, status] {
                if case .hidden = earlyPresentation.travelAdvice(at: at, catchStatus: candidate) {} else {
                    XCTFail("Travel to the origin should not compete with an underway journey")
                }
            }
        }
        for (origin, destination) in [(ashland, locust), (locust, ashland)] {
            let departure = try XCTUnwrap(store.departures(from: origin, to: destination, after: day, limit: 1).first)
            let stops = departure.trip.stopTimes
                .filter { $0.sequence >= departure.originTime.sequence && $0.sequence <= departure.destinationTime.sequence }
                .sorted { $0.sequence < $1.sequence }
                .map { TripDetailStop(station: store.station(for: $0.stopId)!, stopTime: $0) }
            let session = JourneyProgressSession(key: "trip", deepLink:
                "patconext://departure?origin=\(origin.id)&destination=\(destination.id)&departure=\(departure.departureDate.timeIntervalSince1970)",
                originName: origin.name, destinationName: destination.name,
                departure: departure.departureDate, arrival: departure.arrivalDate, stops: [])
            var progress = TripLocationProgress()
            func snapshot(session selected: JourneyProgressSession? = session, key: String = "trip") -> TripDetailPresentation {
                .init(departure: departure, stops: stops, session: selected, tripKey: key, progress: progress)
            }
            let before = departure.departureDate.addingTimeInterval(-60)
            XCTAssertFalse(snapshot().isWaitingForDeparture(at: before))
            XCTAssertTrue(snapshot().isWaitingForDeparture(at: departure.departureDate))
            progress.detectedStationIds = [origin.id]
            XCTAssertTrue(snapshot().isWaitingForDeparture(at: departure.departureDate),
                          "Being at the boarding station is not evidence of departure")
            XCTAssertNil(snapshot().nextStop(at: departure.departureDate))
            XCTAssertNil(snapshot().stationListLocationStatus(at: departure.departureDate))
            XCTAssertNil(snapshot().destinationEstimate(at: departure.departureDate))
            XCTAssertFalse(snapshot().stopCountTitle(at: departure.departureDate).contains("remaining"))
            progress = TripLocationProgress()
            var bluetooth = snapshot()
            let priorStop = stops[1]
            let currentStop = stops[2]
            bluetooth.bluetoothDetectedStations = [currentStop.station.name]
            bluetooth.bluetoothArrivalDates = [currentStop.station.name: departure.departureDate]
            XCTAssertTrue(bluetooth.isUnderway(at: departure.departureDate))
            XCTAssertFalse(bluetooth.displayedPassedStationIds(at: departure.departureDate).contains(priorStop.station.id))
            XCTAssertFalse(bluetooth.displayedPassedStationIds(at: departure.departureDate).contains(currentStop.station.id))
            XCTAssertEqual(bluetooth.nextStop(at: departure.departureDate)?.id, stops[3].id)
            XCTAssertEqual(bluetooth.nextStopSummaryLabel(at: departure.departureDate), "Next expected stop")
            XCTAssertNil(bluetooth.bluetoothPassageText(for: priorStop))
            XCTAssertEqual(bluetooth.stopCountTitle(at: departure.departureDate), "Stops")
            XCTAssertEqual(bluetooth.bluetoothPassageText(for: currentStop),
                "Near station at \(PATCOClock.timeText(departure.departureDate))")
            XCTAssertNil(snapshot(session: nil).bluetoothPassageText(for: priorStop))
            let proposedEstimate = TripLocationProgress.ArrivalEstimate(
                date: departure.arrivalDate.addingTimeInterval(180), basis: "Test", observedAt: before)
            XCTAssertTrue(snapshot().hasTripProgress)
            XCTAssertFalse(snapshot().showsEstimatedProgress(at: before))
            XCTAssertFalse(snapshot().hasDepartureMismatch(at: before))
            var ahead = TripLocationProgress()
            ahead.detectedStationIds = [stops[stops.count - 2].station.id]
            ahead.positionAt = departure.departureDate
            let aheadPresentation = TripDetailPresentation(departure: departure, stops: stops,
                session: session, tripKey: "trip", progress: ahead)
            XCTAssertEqual(aheadPresentation.displayedPassedStationIds(at: departure.departureDate),
                           Set(stops.dropLast().map { $0.station.id }))
            XCTAssertEqual(aheadPresentation.stopCountTitle(at: departure.departureDate), "1 stop remaining")
            XCTAssertTrue(aheadPresentation.hasDepartureMismatch(at: departure.departureDate),
                          "Passed stops belonging to a much later train must warn in both directions")
            XCTAssertNil(snapshot().stationListLocationStatus(at: before))
            XCTAssertNil(snapshot(session: nil).stationListLocationStatus(at: departure.departureDate))
            XCTAssertTrue(snapshot().nextStop(at: before) == nil)
            XCTAssertTrue(snapshot().estimatedArrivalText(for: stops[1], estimate: proposedEstimate, at: before) == nil)
            XCTAssertTrue(snapshot().stopCountTitle(at: before) == "\(stops.count - 1) stops")
            XCTAssertTrue(snapshot().scheduledStops.first?.id == stops[1].id)
            XCTAssertTrue(snapshot().departureTimeText == PATCOClock.timeText(departure.departureDate, relativeTo: departure.arrivalDate))
            XCTAssertTrue(snapshot().arrivalTimeText == PATCOClock.timeText(departure.arrivalDate, relativeTo: departure.departureDate))

            let anchor = stops[1]
            let scheduled = PATCOScheduleStore.scheduleDate(serviceDate: departure.serviceDate,
                timeString: anchor.stopTime.arrival, isSpecialSchedule: departure.isSpecialSchedule)!
            let observed = scheduled.addingTimeInterval(180)
            let fix = CLLocation(coordinate: anchor.station.coordinate, altitude: 0,
                horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: 0, timestamp: observed)
            progress.observe(fix, stations: stops.map(\.station), geometry: nil,
                departure: departure.departureDate, arrival: departure.arrivalDate, now: observed)
            let active = snapshot()
            XCTAssertTrue(active.isUnderway(at: observed))
            XCTAssertFalse(active.isWaitingForDeparture(at: observed))
            XCTAssertNil(active.stationListLocationStatus(at: observed))
            XCTAssertTrue(active.detectedStationIds.contains(anchor.station.id))
            XCTAssertTrue(active.nextStop(at: observed)?.id == stops[2].id)
            XCTAssertTrue(active.nextStop(at: before) == nil)
            XCTAssertTrue(active.nextStopLabel == "Next stop")
            XCTAssertTrue(active.stopCountTitle(at: observed) == "\(stops.count - 2) stops remaining")
            let estimate = active.destinationEstimate(at: observed)!
            XCTAssertTrue(estimate.date == departure.arrivalDate.addingTimeInterval(180))
            XCTAssertTrue(estimate.delayText(scheduled: departure.arrivalDate) == "3 min late")
            XCTAssertFalse(active.hasDepartureMismatch(at: observed))
            var delayedProgress = TripLocationProgress()
            let delayedAt = scheduled.addingTimeInterval(12 * 60)
            let delayedFix = CLLocation(coordinate: anchor.station.coordinate, altitude: 0,
                horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: 0, timestamp: delayedAt)
            delayedProgress.observe(delayedFix, stations: stops.map(\.station), geometry: nil,
                departure: departure.departureDate, arrival: departure.arrivalDate, now: delayedAt)
            let mismatch = TripDetailPresentation(departure: departure, stops: stops, session: session,
                tripKey: "trip", progress: delayedProgress)
            XCTAssertFalse(mismatch.hasDepartureMismatch(at: delayedAt),
                           "A delayed train should not trigger the different-train warning")
            XCTAssertTrue(active.estimatedArrivalText(for: stops.last!, estimate: estimate, at: observed)
                == "Est. arrival \(PATCOClock.timeText(estimate.date, relativeTo: departure.departureDate))")
            XCTAssertTrue(active.timeText(for: anchor, isFinalStop: false) == PATCOClock.timeText(
                PATCOScheduleStore.scheduleDate(serviceDate: departure.serviceDate,
                    timeString: anchor.stopTime.departure, isSpecialSchedule: departure.isSpecialSchedule)!,
                relativeTo: departure.departureDate))
            XCTAssertTrue(active.timeText(for: stops.last!, isFinalStop: true) == active.arrivalTimeText)
            let signalLossTime = observed.addingTimeInterval(121)
            if active.undergroundProjection(at: signalLossTime) != nil {
                XCTAssertNil(active.estimatedStation(at: signalLossTime),
                             "Elapsed time must not claim a nearby station")
                XCTAssertTrue(active.showsEstimatedProgress(at: signalLossTime))
                XCTAssertEqual(active.stationListLocationStatus(at: signalLossTime),
                               "Location unavailable · Progress estimated")
                XCTAssertEqual(active.destinationEstimate(at: signalLossTime)?.date, estimate.date)
                XCTAssertNil(active.arrivalUnavailableText(at: signalLossTime))
                XCTAssertNotNil(active.nextStop(at: signalLossTime))
            } else {
                XCTAssertNil(active.destinationEstimate(at: signalLossTime))
                XCTAssertEqual(active.arrivalUnavailableText(at: signalLossTime),
                               "ETA unavailable · Waiting for location")
                XCTAssertEqual(active.nextStop(at: signalLossTime)?.id, stops[2].id)
            }
            XCTAssertNil(active.destinationEstimate(at: observed.addingTimeInterval(601)))
            let acceptedPassed = active.displayedPassedStationIds(at: observed)
            let acceptedCount = active.stopCountTitle(at: observed)
            let acceptedPosition = active.displayedMapPosition(at: observed)
            for age in [31.0, 121, 300, 599, 601] {
                let later = observed.addingTimeInterval(age)
                XCTAssertEqual(active.displayedPassedStationIds(at: later), acceptedPassed,
                               "Time alone must neither complete stops nor undo progress")
                XCTAssertEqual(active.stopCountTitle(at: later), acceptedCount)
                XCTAssertEqual(active.nextStop(at: later)?.id, stops[2].id)
                XCTAssertEqual(active.displayedMapPosition(at: later)?.coordinate.latitude,
                               acceptedPosition?.coordinate.latitude)
                XCTAssertEqual(active.displayedMapPosition(at: later)?.coordinate.longitude,
                               acceptedPosition?.coordinate.longitude)
            }
            XCTAssertEqual(active.trackingStatusText(at: observed.addingTimeInterval(601)),
                           "Location unavailable · Showing scheduled arrival")
            XCTAssertEqual(active.nextStopLabel(at: observed.addingTimeInterval(601)), "Next expected stop")
            var recoveredProgress = progress
            let recoveredAt = observed.addingTimeInterval(610)
            let recoveredFix = CLLocation(coordinate: stops[2].station.coordinate, altitude: 0,
                horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: 0, timestamp: recoveredAt)
            recoveredProgress.observe(recoveredFix, stations: stops.map(\.station), geometry: nil,
                departure: departure.departureDate, arrival: departure.arrivalDate, now: recoveredAt)
            let recovered = TripDetailPresentation(departure: departure, stops: stops, session: session,
                tripKey: "trip", progress: recoveredProgress)
            XCTAssertTrue(recovered.displayedPassedStationIds(at: recoveredAt).isSuperset(of: acceptedPassed))
            XCTAssertEqual(recovered.nextStop(at: recoveredAt)?.id, stops[3].id)
            XCTAssertEqual(recovered.nextStopLabel(at: recoveredAt), "Next stop")
            XCTAssertNotNil(recovered.destinationEstimate(at: recoveredAt))
            XCTAssertNil(active.arrivalUnavailableText(at: observed))
            XCTAssertNil(snapshot(session: nil).arrivalUnavailableText(at: observed))
            XCTAssertNil(snapshot().arrivalUnavailableText(at: before))
            XCTAssertTrue(snapshot(session: nil).completedStationIds.isEmpty)
            XCTAssertTrue(snapshot(session: nil).destinationEstimate(at: observed) == nil)
            XCTAssertTrue(snapshot(session: nil).estimatedArrivalText(for: stops.last!, estimate: estimate, at: observed) == nil)
            XCTAssertTrue(!snapshot(key: "other-trip").hasTripProgress)
            XCTAssertTrue(snapshot(key: "other-trip").nextStop(at: observed) == nil)

            XCTAssertNil(snapshot().observedDepartureText(for: anchor), "Detection alone is not departure")
            let next = stops[2].station
            let fraction = 220 / anchor.station.location.distance(from: next.location)
            let exitTime = observed.addingTimeInterval(20)
            let exit = CLLocation(coordinate: .init(
                latitude: anchor.station.latitude + (next.latitude - anchor.station.latitude) * fraction,
                longitude: anchor.station.longitude + (next.longitude - anchor.station.longitude) * fraction),
                altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: 10, timestamp: exitTime)
            let straightGeometry = PATCOTrackGeometry(shapes: [stops.map { [$0.station.latitude, $0.station.longitude] }])
            progress.observe(exit, stations: stops.map(\.station), geometry: straightGeometry,
                departure: departure.departureDate, arrival: departure.arrivalDate, now: exitTime)
            XCTAssertEqual(snapshot().observedDepartureText(for: anchor),
                "Observed departure \(PATCOClock.timeText(exitTime, relativeTo: departure.departureDate))")
            XCTAssertNil(snapshot().observedDepartureText(for: stops[0]))
            XCTAssertNil(snapshot().observedDepartureText(for: stops.last!))
            XCTAssertNil(snapshot(session: nil).observedDepartureText(for: anchor))
            XCTAssertNil(snapshot(key: "other-trip").observedDepartureText(for: anchor))
            XCTAssertNil(snapshot(key: "other-trip").displayedMapPosition(at: observed))

            let accepted = snapshot().completedStationIds
            let detected = progress.detectedStationIds
            let rejectedAt = exitTime.addingTimeInterval(5)
            let rejected = CLLocation(coordinate: origin.coordinate, altitude: 0,
                horizontalAccuracy: 2178, verticalAccuracy: 1, course: -1, speed: -1,
                timestamp: rejectedAt)
            progress.observe(rejected, stations: stops.map(\.station), geometry: nil,
                departure: departure.departureDate, arrival: departure.arrivalDate, now: rejectedAt)
            XCTAssertEqual(snapshot().completedStationIds, accepted,
                           "Signal loss must not erase accepted trip progress")
            XCTAssertEqual(progress.detectedStationIds, detected,
                           "Rejected readings must not confirm any station")
            XCTAssertFalse(snapshot(session: nil).showsEstimatedProgress(at: rejectedAt))
            XCTAssertFalse(snapshot(key: "other-trip").showsEstimatedProgress(at: rejectedAt))
            XCTAssertEqual(snapshot().showsEstimatedProgress(at: rejectedAt),
                snapshot().scheduledStops.contains {
                    snapshot().displayedPassedStationIds(at: rejectedAt).contains($0.station.id)
                        && !snapshot().detectedStationIds.contains($0.station.id)
                })

            let end = CLLocation(coordinate: destination.coordinate, altitude: 0,
                horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: 0, timestamp: estimate.date)
            progress.observe(end, stations: stops.map(\.station), geometry: nil,
                departure: departure.departureDate, arrival: departure.arrivalDate, now: estimate.date)
            XCTAssertTrue(snapshot().nextStop(at: estimate.date) == nil)
            XCTAssertTrue(snapshot().destinationEstimate(at: estimate.date) == nil)
        }
        print("Trip detail presentation checks passed: both directions, pre-trip, schedule preservation, station progress, ETA, stale evidence and trip isolation")
    }
}
