import Foundation
import XCTest
@testable import PATCOLogic

final class WidgetPreparationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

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
        XCTAssertTrue(home.contains("deadline: now.addingTimeInterval(WidgetPreparationPolicy.optionalWorkBudget)"))
        XCTAssertEqual(home.components(separatedBy: "guard canStartMaps(deadline: deadline)").count, 3)
        XCTAssertTrue(home.contains("Widget special schedules prepared"))
        XCTAssertTrue(home.contains("result?.schedules ?? cached"))
        XCTAssertTrue(home.contains("scheduleSnapshot: scheduleSnapshot"),
                      "Home entries must reuse the captured cache rather than decode it for every entry")
        for provider in [home, lock] {
            XCTAssertTrue(provider.contains("let scheduleRevision = scheduleSnapshot.revision"))
            XCTAssertFalse(provider.contains("shared?.specialScheduleRevision ?? scheduleSnapshot.revision"),
                           "Do not re-encode and hash schedules inside the entry loop")
        }
        let preparation = home.components(separatedBy: "func timeline(for")[1]
        let scheduleOffset = preparation.range(of: "await specialSchedulesForDepartureWindow")!.lowerBound
        let gpsOffset = preparation.range(of: "await WidgetLocationProvider.currentLocation")!.lowerBound
        XCTAssertLessThan(scheduleOffset, gpsOffset, "Schedule verification must precede optional GPS work")
    }
}
