import Foundation
import XCTest
@testable import PATCOLogic

final class WidgetActionPresentationTests: XCTestCase {
    func testImmediateFeedbackResetsWithEachDeliveredEntry() throws {
        let source = try SourceInspection.widget()
        XCTAssertFalse(source.contains(".invalidatableContent("))
        for kind in ["reverse", "mode", "refresh"] {
            XCTAssertTrue(source.contains("Toggle(isOn: workingAction == .\(kind), intent:"))
            XCTAssertTrue(source.contains(".id(\"\(kind)-\\(renderDate.timeIntervalSinceReferenceDate)\")"))
            if kind != "reverse" {
                XCTAssertTrue(source.contains("guard let progress = WidgetActionProgress.begin(.\(kind)) else { return .result() }\n        WidgetCenter.shared.reloadTimelines"))
            }
        }
        XCTAssertTrue(source.contains("entry.workingActionID = progress.flatMap"))
        XCTAssertTrue(source.contains("WidgetActionProgress.isCurrentPresentation(ticketID:"))
        XCTAssertTrue(source.contains("progress.map { [$0.expiresAt] }"))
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
