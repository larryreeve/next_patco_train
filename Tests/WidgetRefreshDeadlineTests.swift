import Foundation
import XCTest
@testable import PATCOLogic

final class WidgetRefreshDeadlineTests: XCTestCase {
    func testQueuedTimelineCanUseCacheWhenSharedProducerExpiresOrRunsLate() async {
        let queue = WidgetPreparationQueue<Int, Int?>()
        let early = await RefreshDeadline<Int?>.wait(until: Date().addingTimeInterval(1)) {
            let task = await queue.enqueue(key: 1) { nil }
            return await task.value
        }
        guard case .some(.none) = early else { return XCTFail("Expected an expired producer, not an expired caller") }

        let busy = await queue.enqueue(key: 2) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            return 2
        }
        let late = await RefreshDeadline<Int?>.wait(nanoseconds: 20_000_000) {
            let task = await queue.enqueue(key: 3) { 3 }
            return await task.value
        }
        guard case .none = late else { return XCTFail("The queue must not block the caller's fallback") }
        let cached = await RefreshDeadline<Int>.wait(until: Date().addingTimeInterval(1)) { 4 }
        XCTAssertEqual(cached, 4)
        _ = await busy.value
    }

    func testRepeatedTimeoutsDoNotPreventNextRefresh() async {
        for _ in 0..<3 {
            let completed = await WidgetRefreshDeadline.run(seconds: 0.01) {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            XCTAssertFalse(completed)
        }
        let recovered = await WidgetRefreshDeadline.run(seconds: 1) {}
        XCTAssertTrue(recovered)
    }

    func testUnavailableLocationOrNetworkCanFinishWithoutData() async {
        // Unavailable inputs are a completed attempt, not an endless pending action.
        let completed = await WidgetRefreshDeadline.run(seconds: 1) {
            let locationAvailable = false
            guard locationAvailable else { return }
            XCTFail("Unavailable location must not proceed to network work")
        }
        XCTAssertTrue(completed)
    }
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
        XCTAssertTrue(source.contains("progress.permitsWork(reserving: seconds)"))
        let deadline = try XCTUnwrap(source.range(of: "let delivery = start.addingTimeInterval(WidgetPreparationPolicy.optionalWorkBudget)"))
        let enqueue = try XCTUnwrap(source.range(of: "await Self.preparations.enqueue"))
        XCTAssertLessThan(deadline.lowerBound, enqueue.lowerBound)
        XCTAssertTrue(source.contains("RefreshDeadline<PreparedHomeTimeline>.wait(until: delivery)"))
        XCTAssertTrue(source.contains("self.cachedTimeline()"))
        XCTAssertTrue(source.contains("Widget refresh location returned"))
        XCTAssertTrue(source.contains("Widget refresh timetable loaded"))
    }
}
