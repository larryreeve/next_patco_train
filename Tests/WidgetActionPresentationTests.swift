import Foundation
import XCTest
@testable import PATCOLogic

final class WidgetActionPresentationTests: XCTestCase {
    func testDiagnosticCollectionIsOptInAndIndependent() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "widgetRefreshHealth.showIndicator")
        XCTAssertFalse(DiagnosticCollection.allCases.contains { $0.enabled(in: defaults) })
        SharedDiagnosticState.record(.app, origin: nil, destination: nil, revision: 1, defaults: defaults)
        XCTAssertNil(SharedDiagnosticState.snapshot(for: .app, defaults: defaults))
        for option in DiagnosticCollection.allCases {
            defaults.set(true, forKey: option.key)
            XCTAssertEqual(DiagnosticCollection.allCases.filter { $0.enabled(in: defaults) }, [option])
            defaults.set(false, forKey: option.key)
        }
    }

    func testDeliveredTimelineNeverLatchesBusyControlsOrHidesLeaveTime() throws {
        let source = try SourceInspection.widget()
        let home = try String(contentsOfFile: "NextPATCOTrainWidget/HomeWidgetView.swift", encoding: .utf8)
        XCTAssertFalse(home.contains(".invalidatableContent("))
        XCTAssertTrue(home.contains("refreshing: entry.workingAction == .refresh"))
        XCTAssertTrue(home.contains("refreshing ? \"hourglass\" : \"arrow.clockwise\""))
        XCTAssertTrue(home.contains("Toggle(isOn: false, intent: RefreshPATCOWidgetIntent())"))
        XCTAssertTrue(home.contains(".id(refreshDate)"))
        XCTAssertTrue(home.contains("if configuration.isOn {"))
        XCTAssertTrue(home.contains("Image(systemName: \"hourglass\")"))
        XCTAssertFalse(home.contains(".disabled(configuration.isOn)"))
        XCTAssertEqual(home.components(separatedBy: "Toggle(isOn: false, intent: RefreshPATCOWidgetIntent())").count - 1, 2)
        XCTAssertTrue(home.contains("refreshDate: entry.refreshedAt"))
        XCTAssertTrue(home.contains(".id(entry.refreshedAt)"))
        let style = try XCTUnwrap(home.range(of: "struct WidgetActionStyle"))
        XCTAssertFalse(home[..<style.lowerBound].contains("Text(\"Updating train times…\")"))
        XCTAssertTrue(home[style.upperBound...].contains("Text(\"Updating train times…\")"))
        XCTAssertTrue(home.contains("if let leave = leaveByMessage"))
        XCTAssertTrue(home.contains("WidgetTimelinePolicy.leaveByMessage(deadline: deadline"))
        XCTAssertTrue(home.contains("entry.scheduleRefreshSucceeded == false"))
        XCTAssertTrue(home.contains("return \"Saved train times\""))
        XCTAssertTrue(home.contains("Your location is currently unavailable. Try refreshing later."))
        XCTAssertTrue(home.contains("Location unavailable. Try refreshing later."))
        XCTAssertTrue(home.contains("Refresh for leave-by times"))
        XCTAssertTrue(home.contains("Tap \\(icon) for leave-by times"))
        XCTAssertFalse(home.contains("Maps unavailable"))
        XCTAssertFalse(home.contains("GPS unavailable"))
        XCTAssertFalse(home.contains("scheduleEstimateTime"))
        XCTAssertFalse(home.contains("\"Refresh failed\""), "A schedule failure is not a GPS failure")
        XCTAssertFalse(home.contains("Updated · "))
        XCTAssertTrue(home.contains("entry.leaveByDates[id]"))
        XCTAssertTrue(home.contains("configuration.isPressed"))
        XCTAssertEqual(home.components(separatedBy: "Toggle(isOn: false, intent:").count - 1, 4)
        XCTAssertEqual(home.components(separatedBy: "Toggle(isOn: false, intent: RefreshPATCOWidgetIntent())").count - 1, 2)
        for label in ["Reversing route", "Switching travel mode", "Refreshing"] {
            XCTAssertTrue(home.contains(".toggleStyle(WidgetActionStyle(workingLabel: \"\(label)\"))"))
        }
        XCTAssertTrue(home.contains(".accessibilityValue(configuration.isOn ? workingLabel : \"\")"))
        XCTAssertTrue(source.contains("entry.workingActionID = progress.flatMap"))
        XCTAssertTrue(source.contains("WidgetActionProgress.isCurrentPresentation(ticketID:"))
        XCTAssertTrue(source.contains("[progress?.expiresAt, guidanceExpiration, feedback?.expiresAt]"))
    }

    func testReversalPublishesLocalDeparturesBeforeGuidance() throws {
        let source = try SourceInspection.widget()
        let reversal = try XCTUnwrap(source.components(separatedBy: "struct ReversePATCOWidgetRouteIntent").last)
            .components(separatedBy: "struct TogglePATCOReachabilityModeIntent")[0]
        XCTAssertTrue(reversal.contains("location: nil, locationAllowed: false, reuseLoadedStore: true"))
        XCTAssertFalse(reversal.contains("refreshTravelTimeEstimate("))
        XCTAssertFalse(reversal.contains("specialSchedulesForDepartureWindow("))
        XCTAssertFalse(reversal.contains("reloadTimelines(ofKind:"))
        XCTAssertTrue(reversal.contains("WidgetRefreshState.actionCompleted()"))
    }

    func testLocationWorkReleasesBeforeWaitingForSchedule() throws {
        let source = try SourceInspection.widget()
        let intent = try XCTUnwrap(source.components(separatedBy: "struct RefreshPATCOWidgetIntent:").last)
            .components(separatedBy: "struct RefreshPATCOLockScreenWidgetIntent:")[0]
        XCTAssertFalse(intent.contains("await schedule"))
        XCTAssertLessThan(try XCTUnwrap(intent.range(of: "WidgetActionProgress.finish(progress)")).lowerBound,
                          try XCTUnwrap(intent.range(of: "WidgetRefreshState.queueScheduleCheck")).lowerBound)
        XCTAssertTrue(intent.contains("guard WidgetRefreshState.isLatestRefresh(progress.id)"))
        try withStore { root, now in
            let first = try XCTUnwrap(WidgetActionProgress.begin(.refresh, now: now, directory: root))
            WidgetActionProgress.finish(first, directory: root)
            let second = try XCTUnwrap(WidgetActionProgress.begin(.refresh, now: now, directory: root))
            WidgetActionProgress.finish(first, directory: root)
            XCTAssertEqual(WidgetActionProgress.current(now: now, directory: root), second)
        }
    }

    func testRepeatedRefreshRequestsAreAcknowledgedOncePerTap() throws {
        try withStore { root, now in
            for offset in 0...3 {
                let date = now.addingTimeInterval(Double(offset))
                let ticket = try XCTUnwrap(WidgetActionProgress.begin(.refresh, now: date, directory: root))
                XCTAssertTrue(WidgetActionProgress.requestTravelRefresh(ticket, revision: 199,
                    locationTimestamp: date, directory: root))
                func pending(_ revision: Int, after seconds: TimeInterval = 0) -> WidgetActionProgress.TravelRequest? {
                    WidgetActionProgress.pendingTravelRefresh(revision: revision, locationTimestamp: date,
                        now: date.addingTimeInterval(seconds), directory: root)
                }
                XCTAssertNil(pending(199), "Do not race ongoing location work")
                WidgetActionProgress.finish(ticket, directory: root)
                let request = pending(offset == 2 ? 200 : 199, after: offset == 3 ? 181 : 0)
                XCTAssertEqual(request?.id, offset < 2 ? ticket.id : nil)
                if let request {
                    XCTAssertEqual(pending(199, after: 35), request, "Interrupted preparation must be retryable")
                    XCTAssertTrue(WidgetActionProgress.completeTravelRefresh(request, directory: root))
                    XCTAssertFalse(WidgetActionProgress.completeTravelRefresh(request, directory: root))
                }
                XCTAssertNil(pending(199))
            }
        }
    }

    func testFailedMapsRetryHasOneDeadlinePerPress() {
        let date = Date()
        let request = WidgetActionProgress.TravelRequest(id: UUID(), revision: 199, startedAt: date,
                                                          locationTimestamp: date)
        let deadline = date.addingTimeInterval(60)
        XCTAssertEqual(request.mapsRetryDate(now: date, refreshed: false), deadline)
        XCTAssertEqual(request.mapsRetryDate(now: date.addingTimeInterval(35), refreshed: false), deadline)
        XCTAssertNil(request.mapsRetryDate(now: deadline, refreshed: false))
        XCTAssertNil(request.mapsRetryDate(now: date.addingTimeInterval(120), refreshed: false))
        XCTAssertNil(request.mapsRetryDate(now: date, refreshed: true))
    }

    func testLateMapsCompletionCannotClearNextTapOrUseAnOlderFix() throws {
        try withStore { root, now in
            func tap(at date: Date) throws -> UUID {
                let ticket = try XCTUnwrap(WidgetActionProgress.begin(.refresh, now: date, directory: root))
                XCTAssertTrue(WidgetActionProgress.requestTravelRefresh(ticket, revision: 199,
                    locationTimestamp: date, directory: root))
                WidgetActionProgress.finish(ticket, directory: root)
                return ticket.id
            }
            let firstID = try tap(at: now)
            let first = try XCTUnwrap(WidgetActionProgress.pendingTravelRefresh(
                revision: 199, locationTimestamp: now, now: now, directory: root))
            XCTAssertEqual(first.id, firstID)
            let later = now.addingTimeInterval(20)
            let secondID = try tap(at: later)
            XCTAssertFalse(WidgetActionProgress.completeTravelRefresh(first, directory: root))
            for fix in [nil, now, later.addingTimeInterval(-1)] {
                XCTAssertNil(WidgetActionProgress.pendingTravelRefresh(revision: 199,
                    locationTimestamp: fix, now: later, directory: root))
            }
            XCTAssertNil(WidgetActionProgress.pendingTravelRefresh(revision: nil,
                locationTimestamp: later, now: later, directory: root))
            let second = try XCTUnwrap(WidgetActionProgress.pendingTravelRefresh(revision: 199,
                locationTimestamp: later, now: later.addingTimeInterval(35), directory: root))
            XCTAssertEqual(second.id, secondID)
            XCTAssertFalse(second.matches(revision: 200, locationTimestamp: later))
            XCTAssertFalse(second.matches(revision: 199, locationTimestamp: now))
            XCTAssertTrue(WidgetActionProgress.completeTravelRefresh(second, directory: root))
        }
    }

    private func withStore(_ body: (URL, Date) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root, Date())
    }

    func testOnlyActiveControlMatches() throws {
        try withStore { root, now in
            for kind in [WidgetActionProgress.Kind.reverse, .mode, .refresh] {
                let ticket = try XCTUnwrap(WidgetActionProgress.begin(kind, now: now, directory: root))
                for other in [WidgetActionProgress.Kind.reverse, .mode, .refresh] {
                    XCTAssertEqual(WidgetActionProgress.isCurrentPresentation(ticketID: ticket.id,
                        kind: other, now: now, directory: root), other == kind)
                }
                XCTAssertFalse(WidgetActionProgress.isCurrentPresentation(ticketID: nil,
                    kind: nil, now: now, directory: root))
                WidgetActionProgress.finish(ticket, directory: root)
            }
        }
    }

    func testQuickSecondTapWaitsForReleaseAndGetsItsOwnTicket() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try XCTUnwrap(WidgetActionProgress.begin(.refresh, directory: root))
        let retry = Task { await WidgetActionProgress.beginRefresh(directory: root) }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(WidgetActionProgress.current(directory: root), first)
        WidgetActionProgress.finish(first, directory: root)
        let result = await retry.value
        let second = try XCTUnwrap(result)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(WidgetActionProgress.current(directory: root), second)
    }

    func testCancelledWaitDoesNotStealRouteChange() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let route = try XCTUnwrap(WidgetActionProgress.begin(.reverse, directory: root))
        let retry = Task { await WidgetActionProgress.beginRefresh(directory: root) }
        retry.cancel()
        let result = await retry.value
        XCTAssertNil(result)
        XCTAssertEqual(WidgetActionProgress.current(directory: root), route)
    }

    func testInterruptedRefreshCanBeRetriedAtReportedTapIntervals() throws {
        try withStore { root, now in
            var ticket = try XCTUnwrap(WidgetActionProgress.begin(.refresh, now: now, directory: root))
            XCTAssertNil(WidgetActionProgress.begin(.refresh, now: now.addingTimeInterval(1), directory: root))
            for offset in [5.1, 10.2, 24.0] {
                let tap = now.addingTimeInterval(offset)
                let replacement = try XCTUnwrap(WidgetActionProgress.begin(.refresh, now: tap, directory: root))
                WidgetActionProgress.finish(ticket, directory: root)
                XCTAssertEqual(WidgetActionProgress.current(now: tap, directory: root), replacement)
                ticket = replacement
            }
            WidgetActionProgress.finish(ticket, directory: root)
            for kind in [WidgetActionProgress.Kind.mode, .reverse] {
                let other = try XCTUnwrap(WidgetActionProgress.begin(kind, now: now, directory: root))
                XCTAssertNil(WidgetActionProgress.begin(.refresh, now: now.addingTimeInterval(5), directory: root))
                WidgetActionProgress.finish(other, directory: root)
            }
        }
    }

    func testCompletionRejectsBusyTimelineAndAllowsAnotherTap() throws {
        try withStore { root, now in
            for _ in 0..<3 {
                let ticket = try XCTUnwrap(WidgetActionProgress.begin(.refresh, now: now, directory: root))
                XCTAssertNil(WidgetActionProgress.begin(.refresh, now: now, directory: root))
                WidgetActionProgress.finish(ticket, directory: root)
                XCTAssertFalse(WidgetActionProgress.isCurrentPresentation(ticketID: ticket.id,
                    kind: ticket.kind, now: now, directory: root))
                XCTAssertTrue(WidgetActionProgress.isCurrentPresentation(ticketID: nil,
                    kind: nil, now: now, directory: root))
            }
        }
    }

    func testTimeoutClearsPresentationAndAllowsAnotherAction() throws {
        try withStore { root, now in
            let ticket = try XCTUnwrap(WidgetActionProgress.begin(.mode, now: now, directory: root))
            XCTAssertTrue(WidgetActionProgress.isCurrentPresentation(ticketID: ticket.id,
                kind: .mode, now: ticket.expiresAt.addingTimeInterval(-1), directory: root))
            XCTAssertFalse(WidgetActionProgress.isCurrentPresentation(ticketID: ticket.id,
                kind: .mode, now: ticket.expiresAt, directory: root))
            XCTAssertTrue(WidgetActionProgress.isCurrentPresentation(ticketID: nil,
                kind: nil, now: ticket.expiresAt, directory: root))
            XCTAssertNotNil(WidgetActionProgress.begin(.reverse, now: ticket.expiresAt, directory: root))
        }
    }

    func testLateCompletionCannotClearNewActionOfSameKind() throws {
        try withStore { root, now in
            let old = try XCTUnwrap(WidgetActionProgress.begin(.refresh, now: now, directory: root))
            let new = try XCTUnwrap(WidgetActionProgress.begin(.refresh, now: old.expiresAt, directory: root))
            WidgetActionProgress.finish(old, directory: root)
            XCTAssertFalse(WidgetActionProgress.isCurrentPresentation(ticketID: old.id,
                kind: .refresh, now: old.expiresAt, directory: root))
            XCTAssertTrue(WidgetActionProgress.isCurrentPresentation(ticketID: new.id,
                kind: .refresh, now: old.expiresAt, directory: root))
        }
    }

    func testEarlyFailureCleanup() throws {
        try withStore { root, now in
            enum Failure: Error { case unavailable }
            func fail() throws {
                let ticket = try XCTUnwrap(WidgetActionProgress.begin(.reverse, now: now, directory: root))
                defer { WidgetActionProgress.finish(ticket, directory: root) }
                throw Failure.unavailable
            }
            XCTAssertThrowsError(try fail())
            XCTAssertTrue(WidgetActionProgress.isCurrentPresentation(ticketID: nil,
                kind: nil, now: now, directory: root))
        }
    }
}
