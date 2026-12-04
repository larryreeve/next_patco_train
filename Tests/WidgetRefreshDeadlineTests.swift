import Foundation
import XCTest
@testable import PATCOLogic

final class WidgetRefreshDeadlineTests: XCTestCase {
    func testSuccessfulWorkReturnsWithoutWaitingForDeadline() async {
        let start = Date()
        let completed = await WidgetRefreshDeadline.run(seconds: 2) {}
        XCTAssertTrue(completed)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testDeadlineDoesNotWaitForUncooperativeWork() async {
        let start = Date()
        let completed = await WidgetRefreshDeadline.run(seconds: 0.02) {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
                    continuation.resume()
                }
            }
        }
        XCTAssertFalse(completed)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.3)
        // The late completion must not resume the intent a second time.
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    func testCancellationReleasesWaitingCaller() async {
        let task = Task {
            await WidgetRefreshDeadline.run(seconds: 5) {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
        task.cancel()
        let completed = await task.value
        XCTAssertFalse(completed)
    }

    func testRefreshUsesBoundedWorkerAndChecksCancellationBeforePublishing() throws {
        let source = try SourceInspection.widget()
        XCTAssertTrue(source.contains("await WidgetRefreshDeadline.run"))
        XCTAssertTrue(source.contains("!Task.isCancelled"))
        XCTAssertTrue(source.contains("deadline: progress.startedAt.addingTimeInterval(20)"))
        XCTAssertTrue(source.contains("Widget refresh location returned"))
        XCTAssertTrue(source.contains("Widget refresh timetable loaded"))
    }
}
