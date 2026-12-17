import Foundation
import CoreLocation
import XCTest
@testable import PATCOLogic

final class CatchAgreementTests: XCTestCase {
    func testClaimsCoalesceOnlyMatchingWorkAndExpireAfterInterruptedRefresh() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        for work in [SharedRefreshClaim.Work.location, .walking, .driving] {
            let first = try XCTUnwrap(SharedRefreshClaim.begin(work, revision: 1, directory: dir, now: now))
            XCTAssertNil(SharedRefreshClaim.begin(work, revision: 1, directory: dir, now: now))
            let replacement = try XCTUnwrap(SharedRefreshClaim.begin(work, revision: 2, directory: dir, now: now))
            first.finish()
            XCTAssertNil(SharedRefreshClaim.begin(work, revision: 2, directory: dir, now: now))
            let later = now.addingTimeInterval(9)
            let retry = try XCTUnwrap(SharedRefreshClaim.begin(work, revision: 2, directory: dir, now: later))
            replacement.finish()
            XCTAssertNil(SharedRefreshClaim.begin(work, revision: 2, directory: dir, now: later))
            retry.finish()
            XCTAssertNotNil(SharedRefreshClaim.begin(work, revision: 2, directory: dir, now: later))
        }
    }

    func testOnlyApproachWithinRangeAcceleratesRefresh() {
        let now = Date()
        let station = CLLocation(latitude: 40, longitude: -75)
        func fix(_ meters: Double, age: Double = 0) -> CLLocation {
            CLLocation(coordinate: .init(latitude: 40 + meters / 111_195, longitude: -75), altitude: 0,
                       horizontalAccuracy: 10, verticalAccuracy: 10, course: -1, speed: 2,
                       timestamp: now.addingTimeInterval(-age))
        }
        func approaches(_ from: Double, _ to: Double, driving: Bool = false) -> Bool {
            WidgetTimelinePolicy.isApproaching(fix(to), since: fix(from, age: 30), origin: station, driving: driving, now: now)
        }
        XCTAssertTrue(approaches(500, 440))
        XCTAssertFalse(approaches(440, 500))
        XCTAssertFalse(approaches(500, 490))
        XCTAssertFalse(approaches(3500, 3000))
        XCTAssertTrue(approaches(3500, 3000, driving: true))
        XCTAssertFalse(approaches(26000, 25000, driving: true))
        XCTAssertFalse(approaches(200, 100))
    }

    func testRecommendationRequiresConfidenceAndFirstComfortableTrain() {
        let now = Date()
        let cutoff = now.addingTimeInterval(1200)
        func pick(_ time: Date, _ expiry: Date?) -> Int? {
            SharedTripState.firstRecommended(in: [0, 1, 2], at: time, expiry: expiry) { $0 > 0 }
        }
        XCTAssertEqual(pick(cutoff.addingTimeInterval(-1), cutoff), 1)
        XCTAssertNil(pick(cutoff, cutoff))
        XCTAssertNil(pick(now, nil))
    }

    func testPublishedGuidanceAgreesAcrossModesRoutesAndTimeBoundaries() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json"))
        let store = PATCOScheduleStore(feed: try JSONDecoder().decode(PATCOFeed.self, from: data))
        let a = try XCTUnwrap(store.stations.first { $0.name == "Ashland" })
        let b = try XCTUnwrap(store.stations.first { $0.name == "15/16th and Locust" })
        for (origin, destination) in [(a, b), (b, a)] {
            for hour in [0, 12, 23] {
                let start = try XCTUnwrap(PATCOClock.calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: hour)))
                let train = try XCTUnwrap(store.departures(from: origin, to: destination, after: start, limit: 1).first)
                for mode: SharedReachabilityModeStore.Mode in [.walking, .driving] {
                    let allowance = StationAccessAllowance.minutes(driving: mode == .driving)
                    XCTAssertEqual(allowance, mode == .driving ? StationTravelMode.driving.stationBufferMinutes : StationTravelMode.walking.stationBufferMinutes)
                    for spare in [-6, -1, 0, 4, 5] {
                        let now = train.departureDate.addingTimeInterval(-Double(10 + allowance + spare) * 60)
                        let app = SharedTripState.Snapshot(schema: 1, routeRevision: 9,
                            origin: origin, destination: destination, preparedAt: now, departures: [train],
                            scheduleVersion: nil, scheduleExpired: false, scheduleExpiresAt: nil, specialSchedules: [],
                            guidance: .init(location: .init(latitude: origin.latitude + 0.01, longitude: origin.longitude,
                                horizontalAccuracy: 5, timestamp: now), mode: mode, travelMinutes: 10,
                                estimateSource: "Maps estimate", estimateFetchedAt: now), lastBroadcastAt: now)
                        let widget = try JSONDecoder().decode(SharedTripState.Snapshot.self, from: JSONEncoder().encode(app))
                        XCTAssertEqual(app.upcoming(at: now).map(\.departureDate), widget.upcoming(at: now).map(\.departureDate))
                        let expected: SharedTripState.CatchResult.Status = spare >= 5 ? .comfortable : spare >= 0 ? .tight : spare < -5 ? .tooLate : .probablyMissed
                        let result = try XCTUnwrap(widget.catchResult(for: train, at: now))
                        XCTAssertTrue(result.status == expected)
                        var schedule = SpecialScheduleSnapshot()
                        let key = SpecialScheduleSnapshot.key(train.serviceDate)
                        schedule.days[key] = .init(lastCheck: .init(stage: "PDF download failed", detail: "Offline"))
                        XCTAssertNil(app.decision(schedule: schedule).listCatchStatus(for: train, at: now))
                        XCTAssertNil(widget.decision(schedule: schedule, allowRetainedEstimate: true).catchResult(for: train, at: now))
                        schedule.days[key]?.failed = false
                        XCTAssertEqual(app.decision(schedule: schedule).listCatchStatus(for: train, at: now)?.isLikelyToCatch,
                                       expected == .comfortable)
                        XCTAssertEqual(app.catchResult(for: train, at: now)?.leaveBy, result.leaveBy)
                        XCTAssertEqual(result.leaveBy, train.departureDate.addingTimeInterval(-Double(10 + allowance) * 60))
                        XCTAssertNil(widget.catchResult(for: train, at: now.addingTimeInterval(181)))
                    }
                }
            }
        }
    }
}
