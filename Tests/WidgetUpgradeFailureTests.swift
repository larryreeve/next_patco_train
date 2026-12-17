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

    // Build 112 persisted reference-date seconds in routes/modes but ISO dates in schedules.
    func testRelease140OfflineUpgradeBeforeAppLaunch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-13T00:00:00Z"))
        let routeJSON = #"{"manual":false,"revision":1,"savedDestinationId":"14","destinationId":"14","reason":"App route","savedOriginId":"1","originId":"1","updatedAt":818811650.390477}"#
        let routeURL = root.appendingPathComponent("resolved-route.json")
        let snapshotURL = root.appendingPathComponent("snapshot.json")
        if let path = ProcessInfo.processInfo.environment["PATCO_140_UPGRADE_FIXTURE"] {
            // Only read copies of the isolated simulator's pre-launch files.
            let source = URL(fileURLWithPath: path)
            try FileManager.default.copyItem(at: source.appendingPathComponent("resolved-route.json"), to: routeURL)
            try FileManager.default.copyItem(at: source.appendingPathComponent("Schedules/snapshot.json"), to: snapshotURL)
        } else {
            try Data(routeJSON.utf8).write(to: routeURL)
            let feed = try String(contentsOfFile: "NextPATCOTrain/Resources/patco_schedule.json", encoding: .utf8)
            let json = #"{"metadata":{"feedVersion":"21","downloadedAt":"2026-12-12T23:40:50Z","feedStartDate":"20261123","feedEndDate":"20271231","sourceURL":"https://rapid.nationalrtap.org/GTFSFileManagement/UserUploadFiles/13562/PATCO_GTFS.zip"},"feed":\#(feed)}"#
            try Data(json.utf8).write(to: snapshotURL)
        }
        let route = try XCTUnwrap(SharedRouteCoordinator.current(directory: root))
        XCTAssertEqual(route.originId, "1")
        XCTAssertEqual(route.destinationId, "14")
        let cached = try XCTUnwrap(PATCOFeedCache.loadCached(directory: root))
        let selected = try PATCOFeedCache.preferredSchedule(cached: cached, bundled: {
            XCTFail("A usable 1.4 download should not need replacement")
            throw CocoaError(.fileReadNoSuchFile)
        }, now: date)
        let store = PATCOScheduleStore(feed: selected.feed)
        let trip = try XCTUnwrap(SharedTripState.update(store: store, routeRevision: route.revision,
            location: nil, locationAllowed: false, now: date, directory: root)?.snapshot)
        XCTAssertFalse(trip.upcoming(at: date).isEmpty)
        XCTAssertNil(trip.guidance)
        let source = try SourceInspection.widget()
        XCTAssertTrue(source.contains(#"let kind = "NextPATCOTrainWidget""#))
        XCTAssertTrue(source.contains("AppIntentConfiguration(kind: kind, intent: ConfigurationAppIntent.self"))
        XCTAssertTrue(source.contains(".supportedFamilies([.systemSmall, .systemMedium, .systemLarge])"))
    }

    func testRelease140FallbackWithUnreadableRouteAndBackup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "PATCOUpgrade." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let files = ["resolved-route.json", "resolved-route.backup.json", "trip-state.json", "snapshot.json"]
        let damaged = Data("truncated".utf8)
        for file in files { try damaged.write(to: root.appendingPathComponent(file)) }
        XCTAssertNil(SharedRouteCoordinator.current(directory: root))
        XCTAssertNil(PATCOFeedCache.loadCached(directory: root))
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-13T00:00:00Z"))
        let store = PATCOScheduleStore(feed: try PATCOFeedCache.decodeValidatedFeed(
            Data(contentsOf: URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json"))))
        prefs.set("2", forKey: "defaultOriginStationId")
        prefs.set("14", forKey: "defaultDestinationStationId")
        let mode = Data(#"{"originId":"2","mode":"walking","selectedAt":818800000,"isManual":true}"#.utf8)
        prefs.set(mode, forKey: "stickyReachabilityMode")
        XCTAssertEqual(SharedReachabilityModeStore.savedMode(originId: "2", at: date, preferences: prefs), .walking)
        XCTAssertNil(SharedReachabilityModeStore.savedMode(originId: "14", at: date, preferences: prefs))
        let pair = try XCTUnwrap(WidgetRouteRecovery.savedStations(in: store, defaults: prefs))
        let departures = store.departures(from: pair.origin, to: pair.destination, after: date, limit: 500)
        let first = try XCTUnwrap(WidgetRouteRecovery.upcoming(departures, at: date).first)
        XCTAssertEqual(first.origin.id, "2")
        XCTAssertEqual(first.destination.id, "14")
        let later = try XCTUnwrap(WidgetRouteRecovery.upcoming(departures, at: first.departureDate.addingTimeInterval(1)).first)
        XCTAssertGreaterThan(later.departureDate, first.departureDate)
        for file in files { XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(file)), damaged) }
        for id in ["2", "unknown"] {
            prefs.set(id, forKey: "defaultDestinationStationId")
            XCTAssertNil(WidgetRouteRecovery.savedStations(in: store, defaults: prefs))
        }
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
        let reload = try XCTUnwrap(appeared.range(of: "model.requestForegroundReload(reason: \"Main screen opened\")"))
        let model = try String(contentsOfFile: "NextPATCOTrain/HomeScreenModel.swift", encoding: .utf8)
        let method = try XCTUnwrap(model.components(separatedBy: "func requestForegroundReload(").dropFirst().first)
        XCTAssertTrue(method.components(separatedBy: "func requestWidgetReload(")[0].contains("requestWidgetReload(reason: reason, force: true)"))
        let network = try XCTUnwrap(appeared.range(of: "model.refreshForForeground()"))
        XCTAssertLessThan(prepare.lowerBound, reload.lowerBound)
        XCTAssertLessThan(reload.lowerBound, network.lowerBound)
    }
}
