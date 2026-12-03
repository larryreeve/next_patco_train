#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import Foundation
import XCTest

final class WidgetRecoveryTests: XCTestCase {
    func testBothWidgetKindsRecoverRepeatedInterruptionsIndependently() {
        let suite = "WidgetRecoveryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = WidgetTimelineRecovery(kind: "home", build: "40", defaults: defaults)
        let lock = WidgetTimelineRecovery(kind: "lock", build: "40", defaults: defaults)
        let abandonedHome = home.begin()
        let abandonedLock = lock.begin()
        let recoveredHome = WidgetTimelineRecovery(kind: "home", build: "40", defaults: defaults)
        let homeRetry = recoveredHome.begin()
        XCTAssertTrue(homeRetry.useCachedData)
        recoveredHome.complete(homeRetry)
        home.complete(abandonedHome)
        let ordinaryHome = recoveredHome.begin()
        XCTAssertFalse(ordinaryHome.useCachedData)
        recoveredHome.complete(ordinaryHome)
        let lockRetry = lock.begin()
        XCTAssertTrue(lockRetry.useCachedData, "Home recovery must not clear Lock Screen recovery")
        lock.complete(abandonedLock)
        let nextLock = lock.begin()
        XCTAssertTrue(nextLock.useCachedData, "Late completions must not clear a pending retry")
        lock.complete(nextLock)
        let ordinaryLock = lock.begin()
        XCTAssertFalse(ordinaryLock.useCachedData)
        lock.complete(ordinaryLock)
    }

    func testUpgradeAndInterruptedPreparationRecoverWithoutResettingSettings() {
        let suite = "WidgetRecoveryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Ashland", forKey: "savedRoute")
        let old = WidgetTimelineRecovery(kind: "home", build: "1.4.0.36", defaults: defaults)
        let first = old.begin()
        XCTAssertTrue(first.useCachedData)
        old.complete(first)
        let regular = old.begin()
        XCTAssertFalse(regular.useCachedData)
        old.complete(regular)

        // Reconstruct with persisted defaults, as a newly installed extension would.
        let upgraded = WidgetTimelineRecovery(kind: "home", build: "1.4.0.37",
            defaults: UserDefaults(suiteName: suite)!)
        let upgrade = upgraded.begin()
        XCTAssertTrue(upgrade.useCachedData)
        upgraded.complete(upgrade)
        let interrupted = upgraded.begin()
        XCTAssertFalse(interrupted.useCachedData)
        let retry = upgraded.begin()
        XCTAssertTrue(retry.useCachedData)
        upgraded.complete(interrupted)
        let overlapping = upgraded.begin()
        XCTAssertTrue(overlapping.useCachedData, "An older completion cannot acknowledge a newer attempt")
        upgraded.complete(overlapping)
        let restored = upgraded.begin()
        XCTAssertFalse(restored.useCachedData)
        upgraded.complete(restored)
        XCTAssertEqual(defaults.string(forKey: "savedRoute"), "Ashland")
        let lock = WidgetTimelineRecovery(kind: "lock", build: "1.4.0.37", defaults: defaults)
        XCTAssertTrue(lock.begin().useCachedData, "Each widget kind needs its own recovery")
    }

    func testProvidersUseRecoveryBeforeOptionalExternalWork() throws {
        let home = try String(contentsOfFile: "NextPATCOTrainWidget/WidgetTimelineProvider.swift", encoding: .utf8)
        XCTAssertTrue(home.contains("let location = attempt.useCachedData || actionTrip != nil"))
        XCTAssertTrue(home.contains("else if attempt.useCachedData || actionInProgress {\n            SharedSpecialScheduleCache.schedules"))
        XCTAssertTrue(home.contains("if actionTrip == nil && !attempt.useCachedData && !actionInProgress {"))
        XCTAssertTrue(home.contains("defer { recovery.complete(attempt) }"))
        XCTAssertEqual(home.components(separatedBy: "recoveryRefresh: attempt.useCachedData").count, 3)
        let lock = try String(contentsOfFile: "NextPATCOTrainWidget/LockScreenWidget.swift", encoding: .utf8)
        let branch = try XCTUnwrap(lock.range(of: "if attempt.useCachedData {"))
        let network = try XCTUnwrap(lock.range(of: "await NextPATCOTrainWidgetProvider().specialSchedulesForDepartureWindow"))
        XCTAssertLessThan(branch.lowerBound, network.lowerBound)
    }
}
