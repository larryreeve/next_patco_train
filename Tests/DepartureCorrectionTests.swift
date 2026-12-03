import XCTest
@testable import PATCOLogic

final class DepartureCorrectionTests: XCTestCase {
    func testCorrectionPreservesPersistedProgress() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 1800000000)
        let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "2", destinationId: "14",
            manual: true, now: now, directory: directory))
        func session(_ key: String, offset: Double) -> JourneyProgressSession {
            let departure = now.addingTimeInterval(offset)
            return .init(key: key,
                deepLink: "patconext://departure?origin=2&destination=14&departure=\(departure.timeIntervalSince1970)",
                originName: "Ashland", destinationName: "Locust", departure: departure,
                arrival: now.addingTimeInterval(1200), stops: [.init(name: "Locust", arrival: now.addingTimeInterval(1200))])
        }
        _ = SharedRouteCoordinator.beginJourney(session("old", offset: -600), expectedRevision: route.revision,
            now: now, directory: directory)
        var progress = TripLocationProgress()
        progress.detectedStationIds = ["3"]
        progress.positionAt = now
        _ = SharedRouteCoordinator.saveJourneyProgress(progress, key: "old", now: now, directory: directory)
        let updated = SharedRouteCoordinator.beginJourney(session("new", offset: -900),
            expectedRevision: route.revision, now: now, directory: directory)
        XCTAssertEqual(updated?.journey?.key, "new")
        XCTAssertEqual(updated?.journeyProgress, progress)
        XCTAssertEqual(SharedRouteCoordinator.current(directory: directory)?.journeyProgress, progress)
    }

    func testProgressTransferRequiresActiveSameRouteAndStops() {
        let now = Date(timeIntervalSince1970: 1800000000)
        func session(_ key: String, origin: String = "2", destination: String = "14",
                     stops: [String] = ["Woodcrest", "Locust"], offset: Double = 0) -> JourneyProgressSession {
            let departure = now.addingTimeInterval(-600 + offset)
            return .init(key: key,
                deepLink: "patconext://departure?origin=\(origin)&destination=\(destination)&departure=\(departure.timeIntervalSince1970)",
                originName: origin, destinationName: destination, departure: departure,
                arrival: now.addingTimeInterval(1200 + offset),
                stops: stops.map { .init(name: $0, arrival: now.addingTimeInterval(600 + offset)) })
        }
        let old = session("old")
        XCTAssertTrue(old.canTransferProgress(to: session("new", offset: -300), at: now))
        XCTAssertFalse(old.canTransferProgress(to: session("reverse", origin: "14", destination: "2"), at: now))
        XCTAssertFalse(old.canTransferProgress(to: session("express", stops: ["Locust"]), at: now))
        XCTAssertFalse(old.canTransferProgress(to: session("tomorrow", offset: 86400), at: now))
        var cancelled = old
        JourneyCoordinator.transition(&cancelled, event: .cancel)
        XCTAssertFalse(cancelled.canTransferProgress(to: session("new"), at: now))
    }
}
