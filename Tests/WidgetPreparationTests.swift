import Foundation
import XCTest
@testable import PATCOLogic

final class WidgetPreparationTests: XCTestCase {
    @MainActor
    func testRemovalDiscardsQueuedReloadAndBlocksForcedPublication() {
        var widgets: InstalledWidgets = .home
        var reloads = 0
        let coordinator = WidgetReloadCoordinator(installed: { widgets }, reload: { reloads += 1 })
        coordinator.sendReload("Schedule changed", batch: true)
        widgets = []
        coordinator.flushReload()
        coordinator.request(reason: "Route changed", force: true, isActive: { true },
                            publish: { _ in XCTFail("No snapshot should be published") })
        XCTAssertNil(coordinator.pendingAt)
        widgets = .lock
        coordinator.flushReload()
        XCTAssertEqual(reloads, 0, "A later installation must not replay a cancelled reload")
        coordinator.sendReload("Route changed")
        XCTAssertEqual(reloads, 1)
    }

    func testOnlyConfiguredTrainWidgetsEnableWork() {
        XCTAssertTrue(InstalledWidgets.matching([]).isEmpty)
        XCTAssertTrue(InstalledWidgets.matching(["LiveActivity", "Unknown"]).isEmpty)
        XCTAssertEqual(InstalledWidgets.matching(["NextPATCOTrainWidget", "NextPATCOTrainWidget"]), .home)
        XCTAssertEqual(InstalledWidgets.matching(["NextPATCOLockScreenWidget"]), .lock)
        XCTAssertEqual(InstalledWidgets.matching(["NextPATCOTrainWidget", "NextPATCOLockScreenWidget"]), [.home, .lock])
    }

    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    func testWidgetPowerBoundariesAndInstallation() {
        func policy(_ age: TimeInterval) -> WidgetPowerPolicy {
            WidgetPowerPolicy(now: now, lastActivity: now.addingTimeInterval(-age), tracking: false, lowPower: false)
        }
        let day: TimeInterval = 86400
        XCTAssertEqual(policy(7 * day - 1).usage, .normal)
        XCTAssertEqual(policy(7 * day).usage, .reduced)
        XCTAssertEqual(policy(30 * day - 1).usage, .reduced)
        XCTAssertEqual(policy(30 * day).usage, .dormant)
        XCTAssertFalse(policy(0).monitorApproach(installed: false, authorized: true, enabled: true))
        XCTAssertFalse(policy(0).monitorApproach(installed: true, authorized: false, enabled: true))
        XCTAssertFalse(policy(0).monitorApproach(installed: true, authorized: true, enabled: false))
        XCTAssertTrue(policy(7 * day).monitorApproach(installed: true, authorized: true, enabled: true))
        XCTAssertFalse(policy(30 * day).monitorApproach(installed: true, authorized: true, enabled: true))
        XCTAssertNil(policy(0).routineInterval(approaching: false, atStation: false, imminent: false))
        XCTAssertEqual(policy(8 * day).routineInterval(approaching: false, atStation: false, imminent: false), 1800)
        XCTAssertNil(policy(31 * day).routineInterval(approaching: true, atStation: false, imminent: false))
        XCTAssertNil(policy(8 * day).routineInterval(approaching: false, atStation: true, imminent: false))
    }

    func testWidgetPowerOverrides() {
        let low = WidgetPowerPolicy(now: now, lastActivity: now.addingTimeInterval(-3600), tracking: false, lowPower: true)
        XCTAssertEqual(low.routineInterval(approaching: false, atStation: false, imminent: false), 900)
        XCTAssertNil(low.routineInterval(approaching: false, atStation: false, imminent: true))
        let trip = WidgetPowerPolicy(now: now, lastActivity: nil, tracking: true, lowPower: true)
        XCTAssertFalse(trip.conserve)
        XCTAssertTrue(trip.monitorApproach(installed: true, authorized: true, enabled: true))
        let tap = WidgetPowerPolicy(now: now, lastActivity: now, tracking: false, lowPower: true)
        XCTAssertFalse(tap.conserve)
    }

    func testApproachProgressAndBoundariesDoNotFireOnDriftOrRetreat() {
        var monitor = WidgetApproachMonitor()
        let origin = SharedCurrentLocationCache.Snapshot(latitude: 39.86, longitude: -75,
            horizontalAccuracy: 5, timestamp: now).location
        func change(_ meters: Double, _ time: Double, revision: Int = 1,
                    driving: Bool = false, age: Double = 0) -> WidgetApproachMonitor.Change? {
            let date = now.addingTimeInterval(time)
            let fix = SharedCurrentLocationCache.Snapshot(latitude: 39.86 + meters / 111_000, longitude: -75,
                horizontalAccuracy: 5, timestamp: date.addingTimeInterval(-age), speed: driving ? 12 : 1.5)
            return monitor.observe(fix.location, origin: origin, revision: revision, driving: driving, now: date)
        }
        XCTAssertNil(change(1100, 0))
        XCTAssertNil(change(1097, 2))
        XCTAssertNil(change(1150, 8))
        XCTAssertEqual(change(1125, 25), .began)
        XCTAssertNil(change(1090, 45))
        XCTAssertEqual(change(1040, 85), .progress)
        XCTAssertNil(change(150, 90))
        XCTAssertNil(change(100, 92, age: 31))
        XCTAssertEqual(change(100, 95), .entered)
        XCTAssertNil(change(90, 110))
        XCTAssertNil(change(150, 120))
        XCTAssertEqual(change(200, 160), .exited)
        XCTAssertNil(change(30000, 180, revision: 2, driving: true))
        XCTAssertNil(change(26000, 190, revision: 2, driving: true))
        XCTAssertEqual(change(23000, 200, revision: 2, driving: true), .began)
        XCTAssertNil(change(20000, 215, revision: 3, driving: true))
        XCTAssertEqual(change(19000, 250, revision: 3, driving: true), .began)
    }

    func testStationRetryIsBoundedAndDoesNotExtendConfirmation() {
        let suite = "recheck.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func check(_ seconds: Double, left: Bool = false) -> Bool {
            WidgetTimelinePolicy.stationRecheck(revision: 8, confirmed: !left, left: left,
                now: now.addingTimeInterval(seconds), defaults: defaults)
        }
        XCTAssertTrue(check(0))
        XCTAssertTrue(check(2))
        XCTAssertFalse(check(60))
        XCTAssertFalse(check(100, left: true))
        XCTAssertTrue(check(130))
        let next = WidgetTimelinePolicy.nextRefresh(now: now, hasService: true, hasGuidance: true,
            locationTimestamp: now, confirmStation: true)
        XCTAssertEqual(next.date, now.addingTimeInterval(60))
        let fix = SharedCurrentLocationCache.Snapshot(latitude: 39.86, longitude: -75,
            horizontalAccuracy: 10, timestamp: now).location
        XCTAssertFalse(LocationGuidancePolicy.isAtStation(fix, station: fix, now: now.addingTimeInterval(31)))
        XCTAssertTrue(WidgetTimelinePolicy.reusableAutomaticFix(fix, now: now.addingTimeInterval(8)))
        XCTAssertFalse(WidgetTimelinePolicy.reusableAutomaticFix(fix, now: now.addingTimeInterval(11)))
        let moving = SharedCurrentLocationCache.Snapshot(latitude: 39.86, longitude: -75,
            horizontalAccuracy: 10, timestamp: now, speed: 5).location
        XCTAssertFalse(WidgetTimelinePolicy.reusableAutomaticFix(moving, now: now.addingTimeInterval(6)))
    }

    func testOverlappingSourcesAndCoverageUseOnlyDeliveredWindows() {
        typealias Health = WidgetRefreshHealth
        func row(_ age: Double, _ name: String = "Home Screen") -> Health.Run {
            Health.Run(id: UUID(), start: now.addingTimeInterval(-age), kind: name)
        }
        var first = row(605)
        first.finished = now.addingTimeInterval(-600)
        first.serviceWindows = [DateInterval(start: first.start, end: now)]
        first.projectedGaps = [DateInterval(start: now.addingTimeInterval(-360), end: now)]
        first.expiredRecommendations = [DateInterval(start: now.addingTimeInterval(-420), end: now)]
        let manual = row(329, "Manual refresh")
        var app = row(309, "Reload")
        app.activity = .reload
        var second = row(305)
        second.finished = now.addingTimeInterval(-300)
        second.serviceWindows = [DateInterval(start: second.start, end: now)]
        second.projectedGaps = []
        let rows = [first, manual, app, second]
        let timing = Health.Timing(runs: rows, now: now)
        XCTAssertEqual(timing.triggers[second.id], .overlap)
        XCTAssertEqual(timing.evidence[second.id]?.id, app.id)
        XCTAssertTrue(timing.automaticDelays.isEmpty)
        let coverage = Health.Coverage(rows, now: now)
        XCTAssertEqual(coverage.usable, 0.9)
        XCTAssertEqual(coverage.expired, 120)
    }

    func testStationApproachLimitsMovementRefresh() {
        let origin = SharedCurrentLocationCache.Snapshot(latitude: 39.86, longitude: -75,
            horizontalAccuracy: 5, timestamp: now).location
        func eligible(_ latitude: Double, driving: Bool) -> Bool {
            let location = SharedCurrentLocationCache.Snapshot(latitude: latitude, longitude: -75,
                horizontalAccuracy: 5, timestamp: now).location
            return WidgetTimelinePolicy.withinStationApproach(location, origin: origin, driving: driving)
        }
        XCTAssertFalse(eligible(39.861, driving: true))
        XCTAssertTrue(eligible(39.87, driving: false))
        XCTAssertFalse(eligible(39.89, driving: false))
        XCTAssertTrue(eligible(40.06, driving: true))
        XCTAssertFalse(eligible(40.09, driving: true))
        XCTAssertFalse(WidgetTimelinePolicy.withinStationApproach(origin, origin: nil, driving: true))
    }

    func testMovementAcceleratesRefreshOnlyForRecentFixesAndActiveService() {
        func fix(_ speed: Double?, latitude: Double = 39.86, age: Double = 0) -> SharedCurrentLocationCache.Snapshot {
            .init(latitude: latitude, longitude: -75, horizontalAccuracy: 5,
                  timestamp: now.addingTimeInterval(-age), speed: speed)
        }
        let previous = fix(nil, age: 60).location
        for reading in [fix(1.3), fix(15.28), fix(nil, latitude: 39.861)] {
            let moving = WidgetTimelinePolicy.isMoving(reading.location, since: previous, now: now)
            XCTAssertTrue(moving)
            for available in [true, false] {
                let refresh = WidgetTimelinePolicy.nextRefresh(now: now, hasService: true,
                    hasGuidance: available, locationTimestamp: reading.timestamp, moving: moving)
                XCTAssertEqual(refresh.date, now.addingTimeInterval(60))
            }
        }
        XCTAssertFalse(WidgetTimelinePolicy.isMoving(fix(0.1).location, since: previous, now: now))
        XCTAssertFalse(WidgetTimelinePolicy.isMoving(fix(12, age: 181).location, since: previous, now: now))
        XCTAssertEqual(WidgetTimelinePolicy.nextRefresh(now: now, hasService: true, hasGuidance: false,
            locationTimestamp: now.addingTimeInterval(-180), moving: true).date, now.addingTimeInterval(300))
        XCTAssertEqual(WidgetTimelinePolicy.nextRefresh(now: now, hasService: false, hasGuidance: true,
            locationTimestamp: now, moving: true).date, now.addingTimeInterval(1800))
    }

    func testLikelyAutomaticTimingExcludesAppAndWidgetActivity() {
        typealias Health = WidgetRefreshHealth
        func run(_ age: Double, _ activity: Health.Activity? = nil) -> Health.Run {
            let start = now.addingTimeInterval(-age)
            var row = Health.Run(id: UUID(), start: start, kind: activity?.rawValue ?? "Home Screen")
            row.activity = activity
            row.tracksTriggers = true
            row.build = "204"
            if activity == nil {
                row.finished = start.addingTimeInterval(1)
                row.next = start.addingTimeInterval(300)
            }
            return row
        }
        var legacy = run(2000)
        legacy.tracksTriggers = nil
        let first = run(1800)
        let opened = run(700, .foreground)
        let request = run(692, .reload)
        let app = run(690)
        let automatic = run(300)
        var tap = run(200)
        tap = Health.Run(id: tap.id, start: tap.start, kind: "Manual refresh")
        tap.build = "204"
        let widget = run(100, .widget)
        var incomplete = run(1)
        incomplete.finished = nil
        let rows = [legacy, first, opened, run(699), request, app, automatic, tap,
                    run(198), run(190), widget, run(98), incomplete]
        let result = Health.Timing(runs: rows.reversed(), now: now)
        XCTAssertEqual(result.evidence[app.id]?.id, request.id)
        XCTAssertEqual(result.counts[.app], 2)
        XCTAssertEqual(result.counts[.manual], 2)
        XCTAssertEqual(result.counts[.widget], 1)
        XCTAssertEqual(result.counts[.unknown], 1)
        XCTAssertEqual(result.automaticIntervals, [1500, 299])
        XCTAssertEqual(result.automaticDelays, [90])
        XCTAssertEqual(result.lastAutomaticCompletion, automatic.finished)
        XCTAssertEqual(result.activities.count, 3)
    }

    func testOverlappingReloadsShareOnlyTheSamePreparation() async {
        let queue = WidgetPreparationQueue<Int, Int>()
        let gate = AsyncStream<Void>.makeStream()
        let events = AsyncStream<String>.makeStream()
        let first = await queue.enqueue(key: 1) {
            events.continuation.yield("start")
            for await _ in gate.stream {}
            events.continuation.yield("finish")
            return 1
        }
        let duplicate = await queue.enqueue(key: 1) { -1 }
        let nextTap = await queue.enqueue(key: 2) {
            events.continuation.yield("next tap")
            return 2
        }
        let duplicateTap = await queue.enqueue(key: 2) { -2 }
        XCTAssertEqual(first, duplicate)
        XCTAssertNotEqual(first, nextTap)
        XCTAssertEqual(nextTap, duplicateTap)
        gate.continuation.finish()
        let values = await [first.value, duplicate.value, nextTap.value, duplicateTap.value]
        XCTAssertEqual(values, [1, 1, 2, 2])
        events.continuation.finish()
        var sequence: [String] = []
        for await event in events.stream { sequence.append(event) }
        XCTAssertEqual(sequence, ["start", "finish", "next tap"])
        let later = await queue.enqueue(key: 2) { 3 }
        let value = await later.value
        XCTAssertEqual(value, 3, "A completed preparation must not become a stale cache")
    }

    func testBurstDuringSlowMapsRunsOnlyOneFollowUpForNewestTap() async {
        let queue = WidgetPreparationQueue<Int, Int>()
        let gate = AsyncStream<Void>.makeStream()
        let first = await queue.enqueue(key: 0) {
            for await _ in gate.stream {}
            return 0
        }
        var pending: [Task<Int, Never>] = []
        for tap in 1...50 {
            pending.append(await queue.enqueue(key: tap) { tap })
        }
        gate.continuation.finish()
        let initial = await first.value
        XCTAssertEqual(initial, 0)
        for task in pending {
            let result = await task.value
            XCTAssertEqual(result, 50)
        }
    }

    func testTightTrainKeepsFinalMinuteGuidanceUntilDeadlineOrExpiry() {
        func message(secondsLeft: Double, age: Double) -> String? {
            WidgetTimelinePolicy.leaveByMessage(deadline: now.addingTimeInterval(secondsLeft),
                guidanceTimestamp: now.addingTimeInterval(-age), at: now)
        }
        XCTAssertTrue(message(secondsLeft: 61, age: 179)?.hasPrefix("Leave by ") == true)
        XCTAssertTrue(message(secondsLeft: 61, age: 180)?.hasPrefix("Leave by ") == true)
        XCTAssertEqual(message(secondsLeft: 60, age: 30), "Leave now")
        XCTAssertEqual(message(secondsLeft: 0, age: 299), "Leave now")
        XCTAssertNil(message(secondsLeft: -1, age: 30))
        XCTAssertNil(message(secondsLeft: 30, age: 300))
    }

    func testHomeFallbackRequiresUnexpiredStationaryGuidanceAndNoMovement() {
        let stamp = now.addingTimeInterval(-600)
        let fix = SharedCurrentLocationCache.Snapshot(latitude: 39.86, longitude: -75,
            horizontalAccuracy: 5, timestamp: stamp, speed: 0)
        let prior = SharedTripState.Guidance(location: fix, mode: .driving, travelMinutes: 19,
            estimateSource: "Maps estimate", estimateFetchedAt: stamp,
            estimateExpiresAt: stamp.addingTimeInterval(300))
        XCTAssertTrue(prior.canReuseOnHomeScreen(at: now, latest: nil))
        XCTAssertFalse(prior.hasFreshMapsEstimate(at: now))
        XCTAssertFalse(prior.canReuseOnHomeScreen(at: stamp.addingTimeInterval(1200), latest: nil))
        func reuse(_ latitude: Double, _ speed: Double?) -> Bool {
            let next = SharedCurrentLocationCache.Snapshot(latitude: latitude, longitude: -75,
                horizontalAccuracy: 5, timestamp: now, speed: speed)
            return prior.canReuseOnHomeScreen(at: now, latest: next.location)
        }
        XCTAssertTrue(reuse(39.86001, 0))
        XCTAssertFalse(reuse(39.86001, 3))
        // Unknown speed is not proof of movement when the new fix agrees within GPS uncertainty.
        XCTAssertTrue(reuse(39.86001, nil))
        XCTAssertFalse(reuse(39.88, nil))
        XCTAssertFalse(reuse(39.88, 0))
    }

    func testHomeExpiryUsesOlderInputAndKeepsEarlierConfidenceLimit() {
        for mode in [SharedReachabilityModeStore.Mode.walking, .driving] {
            for (gps, maps) in [(0.0, 75.0), (75.0, 0.0), (0.0, 0.0)] {
                let guidance = SharedTripState.Guidance(
                    location: .init(latitude: 39.86, longitude: -75, horizontalAccuracy: 5,
                                    timestamp: now.addingTimeInterval(-gps), speed: 0),
                    mode: mode, travelMinutes: 12, estimateSource: "Maps estimate",
                    estimateFetchedAt: now.addingTimeInterval(-maps), estimateExpiresAt: now.addingTimeInterval(300))
                let cutoff = now.addingTimeInterval(180 - max(gps, maps))
                XCTAssertEqual(guidance.homeWidgetExpiry, cutoff)
                XCTAssertTrue(guidance.allowsHomeGuidance(at: cutoff.addingTimeInterval(-1)))
                XCTAssertFalse(guidance.allowsHomeGuidance(at: cutoff))
                XCTAssertFalse(guidance.allowsHomeGuidance(at: now.addingTimeInterval(1800)))
                let dates = WidgetTimelinePolicy.interactiveEntryDates(now: now,
                    departures: [now.addingTimeInterval(600)], expirations: [guidance.homeWidgetExpiry])
                XCTAssertTrue(dates.contains(cutoff))
                XCTAssertTrue(dates.contains(now.addingTimeInterval(601)))
            }
        }
        let station = SharedTripState.Guidance(
            location: .init(latitude: 39.86, longitude: -75, horizontalAccuracy: 5, timestamp: now, speed: 0),
            mode: nil, travelMinutes: 0, estimateSource: "At station",
            estimateFetchedAt: nil, estimateExpiresAt: nil)
        XCTAssertEqual(station.homeWidgetExpiry, station.expirationDate)
    }

    func testStationaryDisplayRequiresDistinctConsistentFixes() {
        func guidance(_ age: Double, speed: Double? = 0, latitude: Double = 39.86) -> SharedTripState.Guidance {
            let time = now.addingTimeInterval(-age)
            return .init(location: .init(latitude: latitude, longitude: -75, horizontalAccuracy: 5,
                                         timestamp: time, speed: speed),
                         mode: .driving, travelMinutes: 22, estimateSource: "Maps estimate",
                         estimateFetchedAt: time, estimateExpiresAt: time.addingTimeInterval(300))
        }
        var current = guidance(0)
        current.corroborateStationaryPosition(with: guidance(0))
        XCTAssertEqual(current.homeDisplayExpiry, now.addingTimeInterval(1200))
        XCTAssertEqual(current.recommendationExpiry, now.addingTimeInterval(900))
        current.corroborateStationaryPosition(with: guidance(600))
        XCTAssertEqual(current.recommendationExpiry, now.addingTimeInterval(1200))
        XCTAssertEqual(current.renewalDate(at: now), now.addingTimeInterval(600))
        XCTAssertEqual(current.renewalDate(at: now.addingTimeInterval(600)), now.addingTimeInterval(900))
        XCTAssertTrue(current.canDisplayRetainedEstimate(at: now.addingTimeInterval(1799)))
        XCTAssertFalse(current.canDisplayRetainedEstimate(at: now.addingTimeInterval(1800)))
        XCTAssertFalse(current.hasFreshMapsEstimate(at: now.addingTimeInterval(600)))
        var relocated = guidance(0)
        relocated.corroborateStationaryPosition(with: guidance(600, latitude: 39.88))
        XCTAssertEqual(relocated.homeDisplayExpiry, now.addingTimeInterval(180))
        for previous in [guidance(600, speed: 5), guidance(1801)] {
            var single = guidance(0)
            single.corroborateStationaryPosition(with: previous)
            XCTAssertEqual(single.homeDisplayExpiry, now.addingTimeInterval(1200))
        }
        var earlier = guidance(3)
        earlier.corroborateStationaryPosition(with: guidance(10))
        var rapid = guidance(0, speed: nil)
        rapid.corroborateStationaryPosition(with: earlier)
        XCTAssertEqual(rapid.homeDisplayExpiry, now.addingTimeInterval(1800))
        var unknown = guidance(0, speed: nil)
        unknown.corroborateStationaryPosition(with: guidance(10, speed: nil))
        XCTAssertEqual(unknown.homeDisplayExpiry, now.addingTimeInterval(900))
        XCTAssertEqual(unknown.recommendationExpiry, now.addingTimeInterval(300))
        XCTAssertTrue(unknown.canDisplayRetainedEstimate(at: now.addingTimeInterval(180)))
        XCTAssertTrue(unknown.canDisplayRetainedEstimate(at: now.addingTimeInterval(300)))
        XCTAssertFalse(unknown.canDisplayRetainedEstimate(at: now.addingTimeInterval(900)))
        var second = guidance(240, speed: nil)
        second.corroborateStationaryPosition(with: guidance(247, speed: nil))
        XCTAssertEqual(second.homeDisplayExpiry, now.addingTimeInterval(660))
        XCTAssertEqual(second.recommendationExpiry, now.addingTimeInterval(60))
        unknown.corroborateStationaryPosition(with: second)
        XCTAssertEqual(unknown.homeDisplayExpiry, now.addingTimeInterval(1200))
        XCTAssertEqual(unknown.recommendationExpiry, now.addingTimeInterval(900))
        var confirmed = guidance(60, speed: nil)
        confirmed.corroborateStationaryPosition(with: guidance(120))
        unknown.corroborateStationaryPosition(with: confirmed)
        XCTAssertEqual(unknown.homeDisplayExpiry, now.addingTimeInterval(1800))
        var shifted = guidance(0, speed: nil, latitude: 39.861)
        shifted.corroborateStationaryPosition(with: confirmed)
        XCTAssertEqual(shifted.homeDisplayExpiry, now.addingTimeInterval(180))
        XCTAssertFalse(confirmed.canReuseOnHomeScreen(at: now, latest: shifted.location.location))
        var moving = guidance(0, speed: 3)
        moving.corroborateStationaryPosition(with: current)
        XCTAssertEqual(moving.homeDisplayExpiry, moving.expirationDate)
        XCTAssertEqual(moving.recommendationExpiry, now.addingTimeInterval(180))
        let stale = SharedTripState.Guidance(location: moving.location, mode: .driving,
            travelMinutes: 22, estimateSource: "Maps estimate", estimateFetchedAt: now.addingTimeInterval(-1))
        XCTAssertLessThanOrEqual(stale.recommendationExpiry, now)
        XCTAssertFalse(stale.hasFreshMapsEstimate(at: now))
    }

    func testWidgetMapsReuseRequiresRecentNearbyFix() {
        let estimate = SharedTravelTimeEstimateCache.Estimate(originId: "2", sourceLatitude: 39.86,
            sourceLongitude: -75, minutes: 22, fetchedAt: now)
        func matches(_ age: Double, latitude: Double = 39.86) -> Bool {
            let fix = SharedCurrentLocationCache.Snapshot(latitude: latitude, longitude: -75,
                horizontalAccuracy: 5, timestamp: now)
            return estimate.matchesRecentWidgetRequest(at: now.addingTimeInterval(age), location: fix.location)
        }
        XCTAssertTrue(matches(59))
        XCTAssertFalse(matches(60))
        XCTAssertFalse(matches(-1))
        XCTAssertFalse(matches(5, latitude: 39.861))
        let moving = SharedCurrentLocationCache.Snapshot(latitude: 39.86, longitude: -75,
            horizontalAccuracy: 5, timestamp: now.addingTimeInterval(1), speed: 2)
        XCTAssertFalse(estimate.matchesRecentWidgetRequest(at: now.addingTimeInterval(2), location: moving.location))
    }

    func testManualGPSReplacesStaleGuidanceEvenOnSameRoute() {
        func fix(_ age: Double) -> SharedCurrentLocationCache.Snapshot {
            .init(latitude: 39.86, longitude: -75, horizontalAccuracy: 5, timestamp: now.addingTimeInterval(-age))
        }
        func repair(_ age: Double, _ tripAge: Double, _ mapsAge: Double,
                    pending: Bool = false, recovering: Bool = false) -> Bool {
            let old = SharedTripState.Guidance(location: fix(tripAge), mode: .driving,
                travelMinutes: 26, estimateSource: "Maps estimate", estimateFetchedAt: now.addingTimeInterval(-mapsAge))
            return WidgetPreparationPolicy.needsInteractiveUpdate(location: fix(age).location, guidance: old,
                pendingMode: pending, recovering: recovering, now: now)
        }
        XCTAssertTrue(repair(28, 285, 407))
        XCTAssertTrue(repair(3, 186, 308))
        XCTAssertTrue(repair(28, 28, 407))
        XCTAssertFalse(repair(28, 28, 10))
        XCTAssertTrue(repair(28, 28, 10, pending: true))
        XCTAssertFalse(repair(28, 2, 10))
        XCTAssertFalse(repair(181, 285, 407))
        XCTAssertFalse(repair(28, 285, 407, recovering: true))
    }

    func testManualFixPublishesTripBeforeReturningToWidgetKit() throws {
        let actions = try String(contentsOfFile: "NextPATCOTrainWidget/WidgetActions.swift", encoding: .utf8)
        let interactive = try XCTUnwrap(actions.components(separatedBy: "struct RefreshPATCOWidgetIntent:").first)
        let fix = try XCTUnwrap(interactive.range(of: "await WidgetLocationProvider.currentLocation"))
        let recovery = try XCTUnwrap(interactive.range(of: "WidgetActionProgress.requestTravelRefresh"))
        let maps = try XCTUnwrap(interactive.range(of: "await provider.refreshTravelTimeEstimate"))
        let publish = try XCTUnwrap(interactive.range(of: "provider.updateSharedTrip"))
        let ready = try XCTUnwrap(interactive.range(of: "WidgetRefreshState.actionCompleted()"))
        XCTAssertLessThan(fix.lowerBound, recovery.lowerBound)
        XCTAssertLessThan(recovery.lowerBound, maps.lowerBound)
        XCTAssertLessThan(maps.lowerBound, publish.lowerBound)
        XCTAssertLessThan(publish.lowerBound, ready.lowerBound)
        XCTAssertFalse(interactive.contains("specialSchedulesForDepartureWindow("))
    }

    func testAshlandManualRefreshAndOfflineRecoveryUsePublishedRecommendation() throws {
        let tap = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-13T02:18:32Z"))
        let data = try Data(contentsOf: URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json"))
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: data)
        let store = PATCOScheduleStore(feed: feed)
        let origin = try XCTUnwrap(store.ashland)
        let destination = try XCTUnwrap(store.locust)
        let serviceDay = PATCOClock.calendar.startOfDay(for: tap)
        let times = [("21:32:00", "21:58:00"), ("21:52:00", "22:18:00"), ("22:12:00", "22:38:00")]
        let special = PATCOSpecialSchedule(title: "Saturday 12/12", serviceDate: serviceDay,
            sourceURL: URL(string: "https://example.invalid/saturday.pdf")!, trips: times.map { start, end in
                .init(directionId: 0, stopTimes: feed.stops.map { stop in
                    stop.id == origin.id ? start : stop.id == destination.id ? end : ""
                })
            })
        store.applySpecialSchedules([special])
        let trains = store.departures(from: origin, to: destination, after: tap, limit: 500)
            .filter { $0.isSpecialSchedule && !$0.isRemovedBySpecialSchedule }
        XCTAssertEqual(trains.count, 3)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: origin.id,
            destinationId: destination.id, manual: true, now: tap, directory: root))
        let ticket = try XCTUnwrap(WidgetActionProgress.begin(.refresh, now: tap, directory: root))
        let fix = SharedCurrentLocationCache.Snapshot(latitude: origin.latitude + 0.08,
            longitude: origin.longitude, horizontalAccuracy: 5, timestamp: tap)
        XCTAssertTrue(WidgetActionProgress.requestTravelRefresh(ticket, revision: route.revision,
            locationTimestamp: tap, directory: root))
        let published = tap.addingTimeInterval(1)
        let guidance = SharedTripState.Guidance(location: fix, mode: .driving, travelMinutes: 24,
            estimateSource: "Maps estimate", estimateFetchedAt: published)
        let snapshot = SharedTripState.Snapshot(schema: 1, routeRevision: route.revision,
            origin: origin, destination: destination, preparedAt: published, departures: trains,
            scheduleVersion: nil, scheduleExpired: false, scheduleExpiresAt: nil,
            specialSchedules: [special], guidance: guidance, lastBroadcastAt: published)
        try JSONEncoder().encode(snapshot).write(to: root.appendingPathComponent("trip-state.json"), options: .atomic)
        WidgetActionProgress.finish(ticket, directory: root)

        let readAt = tap.addingTimeInterval(2)
        let request = try XCTUnwrap(WidgetActionProgress.pendingTravelRefresh(
            revision: route.revision, locationTimestamp: tap, now: readAt, directory: root))
        func work(_ recent: SharedTripState.Snapshot?, recovery: Bool) -> WidgetPreparationPolicy.Work {
            WidgetPreparationPolicy.work(recovering: recovery, actionInProgress: false,
                recent: recent, location: fix.location, request: request, pendingMode: false, now: readAt)
        }
        XCTAssertEqual(work(nil, recovery: false), .repair, "Interrupted tap must retry Maps before downloads")
        let restored = try XCTUnwrap(SharedTripState.current(directory: root))
        for recovery in [false, true] {
            XCTAssertEqual(work(restored, recovery: recovery), .local)
            XCTAssertFalse(work(restored, recovery: recovery).checksSchedule)
        }
        let results = restored.departures.compactMap { restored.catchResult(for: $0, at: readAt) }
        XCTAssertEqual(results.map(\.status), [.tooLate, .comfortable, .comfortable])
        XCTAssertEqual(results.first(where: { $0.status == .comfortable })?.leaveBy,
                       serviceDay.addingTimeInterval((21 * 60 + 25) * 60))
        let rows = restored.upcoming(at: readAt).map(WidgetDepartureRow.init)
        XCTAssertEqual(rows.map(\.id), trains.map(\.id))
        XCTAssertEqual(rows.map(\.departureDate), trains.map(\.departureDate))
        XCTAssertEqual(rows.map(\.arrivalDate), trains.map(\.arrivalDate))
        XCTAssertTrue(rows.allSatisfy { $0.serviceDate == serviceDay })
        let expired = tap.addingTimeInterval(181)
        XCTAssertTrue(restored.departures.allSatisfy { restored.catchResult(for: $0, at: expired) == nil })
        XCTAssertEqual(restored.upcoming(at: expired).count, 3, "Expired GPS must not remove departures")
    }

    func testSlowPreparationDoesNotStartAnotherMapsRequest() {
        let deadline = now.addingTimeInterval(WidgetPreparationPolicy.optionalWorkBudget)
        XCTAssertTrue(WidgetPreparationPolicy.canStartMaps(deadline: deadline, now: now))
        XCTAssertTrue(WidgetPreparationPolicy.canStartMaps(deadline: deadline, now: now.addingTimeInterval(8)))
        XCTAssertFalse(WidgetPreparationPolicy.canStartMaps(deadline: deadline, now: now.addingTimeInterval(8.01)))
        XCTAssertFalse(WidgetPreparationPolicy.canStartMaps(deadline: deadline, now: now.addingTimeInterval(12)))
        XCTAssertTrue(WidgetPreparationPolicy.canStartMaps(deadline: nil, now: now),
                      "Explicit refresh retains the existing per-request deadline")
    }

    func testFallbackTimelineEndsInRefreshStateWithoutExtraRefreshRequests() {
        let dates = WidgetTimelinePolicy.entryDates(now: now,
            departures: [now.addingTimeInterval(60), now.addingTimeInterval(90_000)], guidanceExpiration: nil)
        XCTAssertFalse(WidgetPreparationPolicy.requiresRefresh(preparedAt: now, entryDate: now))
        XCTAssertFalse(WidgetPreparationPolicy.requiresRefresh(preparedAt: now, entryDate: now.addingTimeInterval(86_399)))
        XCTAssertTrue(WidgetPreparationPolicy.requiresRefresh(preparedAt: now, entryDate: now.addingTimeInterval(86_400)))
        XCTAssertEqual(dates.last, now.addingTimeInterval(86_400))
        XCTAssertTrue(WidgetPreparationPolicy.requiresRefresh(preparedAt: now, entryDate: dates.last!))
    }

    func testBothProvidersWireTerminalFallbackAndCapturedRevision() throws {
        let home = try String(contentsOfFile: "NextPATCOTrainWidget/WidgetTimelineProvider.swift", encoding: .utf8)
        let lock = try String(contentsOfFile: "NextPATCOTrainWidget/LockScreenWidget.swift", encoding: .utf8)
        for provider in [home, lock] {
            XCTAssertTrue(provider.contains("WidgetPreparationPolicy.requiresRefresh(preparedAt: now"))
            XCTAssertTrue(provider.contains("refreshRequired: true"))
            XCTAssertTrue(provider.contains("shared?.routeRevision ?? startingRevision"))
            XCTAssertTrue(provider.contains("timeline.entries.first?.routeRevision != SharedRouteCoordinator.current()?.revision"))
        }
        XCTAssertFalse(lock.contains("$0.originId == route.origin?.id && $0.destinationId == route.destination?.id ? $0.revision"))
        XCTAssertTrue(home.contains("let delivery = start.addingTimeInterval(WidgetPreparationPolicy.optionalWorkBudget)"))
        XCTAssertEqual(home.components(separatedBy: "guard canStartMaps(deadline: deadline)").count, 3)
        XCTAssertTrue(home.contains("WidgetScheduleTransfers.shared.submit(manual: manualCheck)"))
        XCTAssertFalse(home.contains("SharedSpecialScheduleCache.refreshIfNeeded"))
        XCTAssertTrue(home.contains("scheduleSnapshot: scheduleSnapshot"),
                      "Home entries must reuse the captured cache rather than decode it for every entry")
        for provider in [home, lock] {
            XCTAssertTrue(provider.contains("let scheduleRevision = scheduleSnapshot.revision"))
            XCTAssertFalse(provider.contains("shared?.specialScheduleRevision ?? scheduleSnapshot.revision"),
                           "Do not re-encode and hash schedules inside the entry loop")
        }
        let handoff = try XCTUnwrap(home.range(of: "async let handoff: Void = submitScheduleCheck"))
        let gps = try XCTUnwrap(home.range(of: "await WidgetLocationProvider.currentLocation"))
        XCTAssertLessThan(handoff.lowerBound, gps.lowerBound)
        XCTAssertFalse(lock.contains("specialSchedulesForDepartureWindow"))
    }
}
