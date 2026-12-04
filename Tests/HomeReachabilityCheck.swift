#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import XCTest
import CoreLocation
import Foundation

struct HomeReachabilityCheck {
    static func run() throws {
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let store = PATCOScheduleStore(feed: feed)
        let origin = store.stations.first { $0.name == "Ashland" }!
        let destination = store.stations.first { $0.name == "15/16th and Locust" }!
        let now = try XCTUnwrap(PATCOClock.calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 8)))
        let base = try XCTUnwrap(store.departures(from: origin, to: destination, after: now, limit: 1).first)
        func departure(after seconds: Double) -> Departure {
            Departure(trip: base.trip, origin: origin, destination: destination,
                originTime: base.originTime, destinationTime: base.destinationTime, serviceDate: now,
                departureDate: now.addingTimeInterval(seconds), arrivalDate: now.addingTimeInterval(seconds + 1500),
                routeSequenceIndex: 0, isSpecialSchedule: false, isRemovedBySpecialSchedule: false, scheduleAdjustment: nil)
        }
        let departures = [departure(after: -1), departure(after: 1800), departure(after: 7200)]
        func presentation(today: Bool = true, allowed: Bool = true, age: Double = 0,
                          atStation: Bool = false, temporary: Bool = false,
                          displayedDepartures: [Departure]? = nil) -> HomeReachabilityPresentation {
            let departures = displayedDepartures ?? departures
            let location = SharedCurrentLocationCache.Snapshot(
                latitude: origin.latitude + (atStation ? 0 : 0.01), longitude: origin.longitude,
                horizontalAccuracy: 5, timestamp: now.addingTimeInterval(-age))
            let trip = SharedTripState.Snapshot(schema: 1, routeRevision: 1, origin: origin,
                destination: destination, preparedAt: now, departures: departures,
                scheduleVersion: nil, scheduleExpired: false, scheduleExpiresAt: nil, specialSchedules: [],
                guidance: .init(location: location, mode: .driving, travelMinutes: 10,
                    estimateSource: "Maps estimate", estimateFetchedAt: now.addingTimeInterval(-age)),
                lastBroadcastAt: now)
            return .init(isViewingToday: today, departures: departures, sharedTrip: trip,
                authorizationStatus: allowed ? .authorizedAlways : .denied,
                reachabilityLocation: nil, isUsingTemporaryStationRoute: temporary,
                drivingEstimateInFlight: false, driveTimeEstimate: nil, walkingTimeEstimate: nil)
        }
        let current = presentation()
        let baseTrip = try XCTUnwrap(current.sharedTrip)
        let locationSnapshot = try XCTUnwrap(baseTrip.guidance?.location)
        let missingEstimate = SharedTripState.Snapshot(schema: 1, routeRevision: 1,
            origin: origin, destination: destination, preparedAt: now, departures: departures,
            scheduleVersion: nil, scheduleExpired: false, scheduleExpiresAt: nil, specialSchedules: [],
            guidance: .init(location: locationSnapshot, mode: .driving, travelMinutes: 0,
                            estimateSource: "Driving estimate unavailable"), lastBroadcastAt: now)
        func duringPublication(estimate: TravelTimeEstimate?, allowed: Bool = true) -> HomeReachabilityPresentation {
            .init(isViewingToday: true, departures: departures, sharedTrip: missingEstimate,
                authorizationStatus: allowed ? .authorizedAlways : .denied,
                reachabilityLocation: locationSnapshot.location, isUsingTemporaryStationRoute: false,
                drivingEstimateInFlight: true, driveTimeEstimate: estimate, walkingTimeEstimate: nil)
        }
        let localEstimate = TravelTimeEstimate(originId: origin.id, sourceLocation: locationSnapshot.location,
            minutes: 10, fetchedAt: now.addingTimeInterval(-10))
        let publishing = duringPublication(estimate: localEstimate)
        XCTAssertTrue(publishing.reachabilityGuidance(at: now)?.title.hasPrefix("Arrive at") == true)
        XCTAssertNotNil(publishing.listCatchStatus(for: departures[1], at: now))
        XCTAssertEqual(publishing.guidanceTrip(at: now)?.guidance?.estimateFetchedAt, localEstimate.fetchedAt)
        XCTAssertEqual(duringPublication(estimate: nil).reachabilityGuidance(at: now)?.title, "Calculating driving time…")
        for invalid in [
            TravelTimeEstimate(originId: destination.id, sourceLocation: locationSnapshot.location, minutes: 10, fetchedAt: now),
            TravelTimeEstimate(originId: origin.id, sourceLocation: locationSnapshot.location, minutes: 10, fetchedAt: now.addingTimeInterval(-301)),
            TravelTimeEstimate(originId: origin.id, sourceLocation: destination.location, minutes: 10, fetchedAt: now)
        ] {
            XCTAssertEqual(duringPublication(estimate: invalid).reachabilityGuidance(at: now)?.title, "Calculating driving time…")
            XCTAssertNil(duringPublication(estimate: invalid).listCatchStatus(for: departures[1], at: now))
        }
        XCTAssertNil(duringPublication(estimate: localEstimate, allowed: false).listCatchStatus(for: departures[1], at: now))
        XCTAssertTrue(current.visibleDepartures(at: now).count == 3)
        XCTAssertNil(current.listCatchStatus(for: departures[0], at: now),
                     "Recently departed trains stay selectable without catchability recommendations")
        XCTAssertTrue(current.listCatchStatus(for: departures[1], at: now)?.isLikelyToCatch == true)
        XCTAssertNotNil(current.listCatchStatus(for: departures[2], at: now)?.leaveByText)
        for seconds in [3600.0, 3780, 7200, 14400] {
            let later = departure(after: seconds)
            let earlyMorning = presentation(displayedDepartures: [later])
            XCTAssertNotNil(earlyMorning.currentReachabilityMode(at: now))
            XCTAssertTrue(earlyMorning.reachabilityGuidance(at: now)?.title.hasPrefix("Arrive at") == true)
            XCTAssertNotNil(earlyMorning.listCatchStatus(for: later, at: now)?.leaveByText)
            XCTAssertNil(presentation(today: false, displayedDepartures: [later]).listCatchStatus(for: later, at: now))
            XCTAssertNil(presentation(allowed: false, displayedDepartures: [later]).listCatchStatus(for: later, at: now))
            XCTAssertNil(presentation(age: 181, displayedDepartures: [later]).listCatchStatus(for: later, at: now))
        }
        XCTAssertTrue(current.catchStatus(for: departures[2], at: now) != nil)
        XCTAssertTrue(current.hasReliableDepartureEstimate(at: now))
        XCTAssertTrue(presentation(today: false).visibleDepartures(at: now).count == 3)
        XCTAssertTrue(presentation(today: false).catchStatus(for: departures[1], at: now) == nil)
        XCTAssertTrue(presentation(allowed: false).catchStatus(for: departures[1], at: now) == nil)
        XCTAssertTrue(presentation(age: 181).usableReachabilityLocation(at: now) == nil)
        XCTAssertEqual(presentation(age: 181).reachabilityUnavailableMessage(at: now),
                       "Location unavailable. Your arrival time can't be estimated.")
        XCTAssertNil(current.reachabilityUnavailableMessage(at: now))
        XCTAssertNil(presentation(today: false).reachabilityUnavailableMessage(at: now))
        XCTAssertTrue(presentation(allowed: false).reachabilityUnavailableMessage(at: now)?.contains("Enable Location Services") == true)
        func withoutGuidance(location: CLLocation?) -> HomeReachabilityPresentation {
            .init(isViewingToday: true, departures: departures, sharedTrip: presentation(age: 181).sharedTrip,
                  authorizationStatus: .authorizedAlways, reachabilityLocation: location,
                  isUsingTemporaryStationRoute: false, drivingEstimateInFlight: false,
                  driveTimeEstimate: nil, walkingTimeEstimate: nil)
        }
        let freshLocation = CLLocation(coordinate: origin.location.coordinate, altitude: 0,
                                       horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: now)
        XCTAssertEqual(withoutGuidance(location: freshLocation).reachabilityUnavailableMessage(at: now),
                       "Tap Refresh to see trains you can catch.")
        XCTAssertEqual(withoutGuidance(location: nil).reachabilityUnavailableMessage(at: now),
                       "Location unavailable. Your arrival time can't be estimated.")
        XCTAssertTrue(!presentation(age: 301).hasReliableDepartureEstimate(at: now))
        XCTAssertTrue(presentation(atStation: true).isAtDepartureStation(at: now))
        XCTAssertTrue(presentation(atStation: true).listCatchStatus(for: departures[1], at: now) == nil)
        XCTAssertTrue(presentation(age: 301, temporary: true).reachabilityGuidance(at: now)?.systemImage == "tram.fill")
        print("Home reachability checks passed: future dates, permission, stale guidance, station presence, list filtering and temporary routes")
    }
}
