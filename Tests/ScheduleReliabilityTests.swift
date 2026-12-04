import Foundation
import XCTest
@testable import PATCOLogic

final class ScheduleReliabilityTests: XCTestCase {
    func testWidgetScheduleDeadlineReturnsWithoutWaitingForSlowFetch() async {
        let result = await SpecialScheduleRefreshDeadline.wait(nanoseconds: 1_000_000) {
            try? await Task.sleep(nanoseconds: 200_000_000)
            return .init(schedules: [], lastChecked: Date(), failed: false)
        }
        XCTAssertNil(result, "A slow fetch must release the widget action at its deadline")
    }

    func testWidgetScheduleDeadlineAcceptsPromptResult() async {
        let result = await SpecialScheduleRefreshDeadline.wait {
            .init(schedules: [], lastChecked: Date(), failed: false)
        }
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.failed, false)
    }

    private let baseURL = URL(string: "https://www.ridepatco.org/schedules/schedules.asp")!
    private let listing = "<li><a href='TW_2026-12-31.pdf'>Thursday, December 31, 2026</a></li>"
    private func page(_ body: String) -> String { "<h2><b>Special Schedule(s)</h2></b><ul>\(body)</ul>" }

    func testLiveScheduleVerificationWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["PATCO_VERIFY_LIVE_SCHEDULES"] == "1" else {
            throw XCTSkip("Opt-in check of PATCO's live listing and PDFs")
        }
        let calendar = PATCOClock.calendar
        let today = calendar.startOfDay(for: Date())
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let result = try await PATCOSpecialScheduleLoader.refreshSchedules(for: [today, tomorrow],
            calendar: calendar, optionalDates: [yesterday])
        XCTAssertTrue(result.failedDates.isEmpty, "A listed PDF could not be read: \(result.failedDates)")
        XCTAssertEqual(result.completedDates.count, 3)
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let store = PATCOScheduleStore(feed: feed)
        store.applySpecialSchedules(result.schedules)
        let lindenwold = try XCTUnwrap(store.stations.first { $0.code == "1" })
        let locust = try XCTUnwrap(store.stations.first { $0.code == "14" })
        for schedule in result.schedules {
            for (origin, destination, direction) in [(lindenwold, locust, 0), (locust, lindenwold, 1)] {
                let printed = schedule.trips.filter { $0.directionId == direction }
                XCTAssertFalse(printed.isEmpty)
                let departures = store.departures(from: origin, to: destination,
                    after: schedule.serviceDate, limit: nil)
                for trip in printed {
                    let start = try XCTUnwrap(PATCOScheduleStore.scheduleDate(serviceDate: schedule.serviceDate,
                        timeString: trip.stopTimes[0], isSpecialSchedule: true, clockOccurrence: trip.clockOccurrence))
                    let end = try XCTUnwrap(PATCOScheduleStore.scheduleDate(serviceDate: schedule.serviceDate,
                        timeString: trip.stopTimes[13], isSpecialSchedule: true, clockOccurrence: trip.clockOccurrence))
                    XCTAssertTrue(departures.contains {
                        $0.isSpecialSchedule && $0.departureDate == start && $0.arrivalDate == end
                    }, "Printed trip was not applied: \(schedule.sourceURL), direction \(direction), \(start)")
                }
                print("LIVE PDF applied: \(schedule.sourceURL), direction \(direction), \(printed.count) trips")
            }
        }
    }

    func testScheduleListingAllowsSupportingDetailsLinks() throws {
        // PATCO's November 19 listing uses optional LI end tags and a news link.
        let html = page("""
        <LI><A HREF="https://www.ridepatco.org/schedules/TW_2026-11-18_Rev4.pdf">Wednesday, November 18, 2026</A> | Priority Trackwork Schedule Until 7 p.m. <A HREF="https://www.ridepatco.org/news/Special-PATCO-Schedule-in-Effect-Until-7-pm-Wednesday-November-18.html">Details.</A>
        <LI><A HREF="https://www.ridepatco.org/schedules/TW_2026-11-19.pdf">Thursday, November 19, 2026</A>
        """)
        let links = try PATCOSpecialScheduleLoader.validatedScheduleLinks(from: html,
            baseURL: baseURL, calendar: PATCOClock.calendar)
        XCTAssertEqual(links.map { $0.url.lastPathComponent }, ["TW_2026-11-18_Rev4.pdf", "TW_2026-11-19.pdf"])
    }

    func testSupportingLinksCannotHideInvalidScheduleEntries() {
        for body in [
            listing + "<li><a href='news.html'>Details</a></li>",
            listing.replacingOccurrences(of: "</li>", with: "<a href='unknown.pdf'>New schedule</a></li>"),
            "<li><a href='news.html'>Details</a></li>",
            listing.replacingOccurrences(of: "</li>", with: "<a href='TW_2027-01-01.pdf'>Friday, January 1, 2027</a></li>")
        ] {
            XCTAssertThrowsError(try PATCOSpecialScheduleLoader.validatedScheduleLinks(from: page(body),
                baseURL: baseURL, calendar: PATCOClock.calendar))
        }
    }

    func testOnlyRecognizedCompleteListingsCanClearCachedSchedules() throws {
        func parse(_ html: String) throws -> [SpecialScheduleLink] {
            try PATCOSpecialScheduleLoader.validatedScheduleLinks(from: html, baseURL: baseURL, calendar: PATCOClock.calendar)
        }
        XCTAssertEqual(try parse(page(listing)).count, 1)
        XCTAssertTrue(try parse(page(" \n ")).isEmpty)
        for invalid in ["<html>Temporarily unavailable</html>", listing,
                        page(listing.replacingOccurrences(of: "Thursday, December 31, 2026", with: "12/31")),
                        page("<li><a href='changed-format'>New schedule</a></li>"),
                        page(listing).replacingOccurrences(of: "</ul>", with: ""),
                        page("Service unavailable")] {
            XCTAssertThrowsError(try parse(invalid))
        }
    }

    func testFailedTomorrowRetainsItsCacheWhileTodayIsReplaced() async throws {
        let calendar = PATCOClock.calendar
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31))!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day)!
        let html = page(listing + "<li><a href='TW_2027-01-01.pdf'>Friday, January 1, 2027</a></li>")
        let links = try PATCOSpecialScheduleLoader.validatedScheduleLinks(from: html, baseURL: baseURL, calendar: calendar)
        func schedule(_ link: SpecialScheduleLink, title: String) -> PATCOSpecialSchedule {
            .init(title: title, serviceDate: link.date, sourceURL: link.url,
                  trips: [.init(directionId: 0, stopTimes: ["10:00:00", "10:30:00"])])
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = SpecialScheduleSnapshotStore(directory: root)
        func publish(_ batch: SpecialScheduleBatch, dates: [Date]) throws {
            let request = try XCTUnwrap(cache.begin(dates: dates, now: day, interval: 900, force: true))
            try cache.complete(request, batch: batch, now: day)
        }
        let old = links.map { schedule($0, title: "Old") }
        try publish(.init(schedules: old, completedDates: [day, tomorrow]), dates: [day, tomorrow])
        let result = try await PATCOSpecialScheduleLoader.fetchSchedules(links: links, dates: [day, tomorrow], calendar: calendar) { link in
            if link.date == tomorrow { throw URLError(.notConnectedToInternet) }
            return schedule(link, title: "Fresh")
        }
        XCTAssertEqual(result.completedDates, [day])
        XCTAssertEqual(result.failedDates, [tomorrow])
        try publish(result, dates: [day, tomorrow])
        let cached = try cache.read().schedules(for: [day, tomorrow])
        XCTAssertEqual(cached.first { $0.serviceDate == day }?.title, "Fresh")
        XCTAssertEqual(cached.first { $0.serviceDate == tomorrow }?.title, "Old")
        let absent = try await PATCOSpecialScheduleLoader.fetchSchedules(links: [], dates: [day], calendar: calendar) { _ in
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(absent.completedDates, [day])
        XCTAssertTrue(absent.failedDates.isEmpty)
        try publish(absent, dates: [day])
        let remaining = try cache.read().schedules(for: [day, tomorrow])
        XCTAssertEqual(remaining.map(\.serviceDate), [tomorrow])
        let firstFailed = try await PATCOSpecialScheduleLoader.fetchSchedules(links: links, dates: [day, tomorrow], calendar: calendar) { link in
            if link.date == day { throw URLError(.cannotParseResponse) }
            return schedule(link, title: "Fresh tomorrow")
        }
        XCTAssertEqual(firstFailed.failedDates, [day])
        XCTAssertEqual(firstFailed.completedDates, [tomorrow], "Continue after an earlier date fails")
        let failure = try XCTUnwrap(SharedWidgetDiagnostics.events.first {
            $0.title == "Special schedule check failed"
                && $0.detail.contains(SpecialScheduleSnapshot.key(day))
        })
        XCTAssertTrue(failure.detail.contains("TW_2026-12-31.pdf"))
        XCTAssertTrue(failure.detail.contains("NSURLErrorDomain"))
        XCTAssertTrue(failure.detail.contains("Code=-1017"))
    }

    func testCancellationDoesNotBecomeMissingSchedule() async {
        let links = PATCOSpecialScheduleLoader.specialScheduleLinks(from: listing, baseURL: baseURL, calendar: PATCOClock.calendar)
        do {
            _ = try await PATCOSpecialScheduleLoader.fetchSchedules(links: links, dates: links.map(\.date), calendar: PATCOClock.calendar) { _ in
                throw CancellationError()
            }
            XCTFail("Cancellation must propagate before publishing")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testAbsentSelectedDateDoesNotInheritAdjacentPDFFailures() async throws {
        let calendar = PATCOClock.calendar
        let selected = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))!
        let previous = calendar.date(byAdding: .day, value: -1, to: selected)!
        let next = calendar.date(byAdding: .day, value: 1, to: selected)!
        let links = [previous, next].map {
            SpecialScheduleLink(title: "Adjacent schedule", date: $0, url: baseURL)
        }
        let batch = try await PATCOSpecialScheduleLoader.fetchSchedules(
            links: links, dates: [selected, next, previous], calendar: calendar
        ) { _ in throw URLError(.cannotParseResponse) }
        XCTAssertEqual(batch.completedDates, [selected])
        XCTAssertFalse(batch.failed(on: selected.addingTimeInterval(3600), calendar: calendar))
        XCTAssertTrue(batch.failed(on: previous, calendar: calendar))
        XCTAssertTrue(batch.failed(on: next, calendar: calendar))
        XCTAssertFalse(batch.failedDates.isEmpty, "Overnight planning must still see incomplete checks")
    }

    func testAtomicSnapshotFailureAndLegacyMigration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let feed = try PATCOFeedCache.decodeValidatedFeed(Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        func metadata(_ version: String) -> PATCOFeedMetadata {
            .init(downloadedAt: Date(timeIntervalSince1970: 1800000000), feedStartDate: feed.startDate ?? "",
                  feedEndDate: feed.endDate ?? "", feedVersion: version, lastUpdatedAt: nil,
                  previousFeedVersion: nil, sourceURL: baseURL)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(feed).write(to: directory.appendingPathComponent("patco_schedule.json"))
        try encoder.encode(metadata("legacy")).write(to: directory.appendingPathComponent("metadata.json"))
        XCTAssertEqual(PATCOFeedCache.loadCached(directory: directory)?.metadata?.feedVersion, "legacy")
        try PATCOFeedCache.save(feed, metadata: metadata("snapshot"), directory: directory)
        XCTAssertEqual(PATCOFeedCache.loadCached(directory: directory)?.metadata?.feedVersion, "snapshot")
        XCTAssertThrowsError(try PATCOFeedCache.save(feed, metadata: metadata("failed"), directory: directory,
            write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }))
        XCTAssertEqual(PATCOFeedCache.loadCached(directory: directory)?.metadata?.feedVersion, "snapshot")
        XCTAssertEqual(PATCOFeedCache.loadSnapshot(directory: directory)?.feed.trips.count, feed.trips.count)
        try Data("broken".utf8).write(to: directory.appendingPathComponent("snapshot.json"))
        XCTAssertNil(PATCOFeedCache.loadCached(directory: directory), "Corrupt snapshots must not resurrect stale legacy metadata")
    }
}
