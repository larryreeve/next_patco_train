#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import Foundation
import XCTest

final class WidgetUpgradeFailureTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-11-18T15:00:00Z")!

    private func feed(start: String = "20261101", end: String, version: String) throws -> PATCOFeed {
        let base = try PATCOFeedCache.decodeValidatedFeed(Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        return PATCOFeed(generatedFrom: base.generatedFrom, feed: ["feed_version": version],
            route: base.route, stops: base.stops, calendars: base.calendars.map {
                ServiceCalendar(serviceId: $0.serviceId, weekdays: $0.weekdays, startDate: start, endDate: end)
            }, calendarDates: [], trips: base.trips)
    }

    func testExpiredDownloadDoesNotHideUsableUpgradeSchedule() throws {
        let expired = try feed(end: "20261117", version: "old")
        let installed = try feed(end: "20261231", version: "installed")
        let selected = try PATCOFeedCache.preferredSchedule(cached: (expired, nil), bundled: { installed }, now: now)
        XCTAssertEqual(selected.feed.feed["feed_version"], "installed")
        XCTAssertFalse(selected.feed.isExpired(on: now))
        let store = PATCOScheduleStore(feed: selected.feed)
        let origin = try XCTUnwrap(store.ashland)
        let destination = try XCTUnwrap(store.locust)
        XCTAssertFalse(store.departures(from: origin, to: destination, after: now, limit: 3).isEmpty)
    }

    func testValidDownloadIsNotReplacedByBundledData() throws {
        let downloaded = try feed(end: "20261231", version: "downloaded")
        let selected = try PATCOFeedCache.preferredSchedule(cached: (downloaded, nil), bundled: {
            XCTFail("Do not load or downgrade a valid download")
            throw CocoaError(.fileReadNoSuchFile)
        }, now: now)
        XCTAssertEqual(selected.feed.feed["feed_version"], "downloaded")
    }

    func testUnusableBundlePreservesExpiredCacheAndDoesNotInventService() throws {
        let expired = try feed(end: "20261117", version: "old")
        for installed in [try feed(end: "20261116", version: "older"),
                          try feed(start: "20261201", end: "20261231", version: "future")] {
            let selected = try PATCOFeedCache.preferredSchedule(cached: (expired, nil), bundled: { installed }, now: now)
            XCTAssertEqual(selected.feed.feed["feed_version"], "old")
            XCTAssertTrue(selected.feed.isExpired(on: now))
        }
        let selected = try PATCOFeedCache.preferredSchedule(cached: (expired, nil), bundled: {
            throw CocoaError(.fileReadNoSuchFile)
        }, now: now)
        XCTAssertEqual(selected.feed.feed["feed_version"], "old")
        XCTAssertThrowsError(try PATCOFeedCache.preferredSchedule(cached: nil, bundled: {
            throw CocoaError(.fileReadNoSuchFile)
        }, now: now))
    }

    func testColdLaunchExplicitlyRequestsReloadAfterLocalPreparation() throws {
        let source = try String(contentsOfFile: "NextPATCOTrain/ContentView.swift", encoding: .utf8)
        let appeared = source.components(separatedBy: ".onAppear {")[1]
            .components(separatedBy: ".onReceive(refreshTimer)")[0]
        let prepare = try XCTUnwrap(appeared.range(of: "model.refreshDepartures()"))
        let reload = try XCTUnwrap(appeared.range(of: "model.requestWidgetReload(reason: \"Main screen opened\", force: true)"))
        let network = try XCTUnwrap(appeared.range(of: "model.refreshForForeground()"))
        XCTAssertLessThan(prepare.lowerBound, reload.lowerBound)
        XCTAssertLessThan(reload.lowerBound, network.lowerBound)
    }
}
