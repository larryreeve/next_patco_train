import Foundation
import Darwin
import CoreLocation
import XCTest
@testable import PATCOLogic

final class SpecialScheduleFreshnessTests: XCTestCase {
    func testPDFValidationUsesOnlyStrongSingleTags() {
        XCTAssertEqual(SpecialScheduleCheck.strongETag("\"v1\""), "\"v1\"")
        for value in ["", "v1", "W/\"v1\"", "\"v1\", \"v2\"", "\"a\nb\""] {
            XCTAssertNil(SpecialScheduleCheck.strongETag(value))
        }
    }

    private func beginPDFCheck(_ store: SpecialScheduleSnapshotStore) throws -> (UUID, SpecialScheduleLink, String) {
        let schedule = special(now)
        let hash = PATCOSpecialScheduleLoader.pdfFingerprint(Data("original".utf8))
        let check = SpecialScheduleCheck(stage: "Parsed", detail: "Original", sourceURL: schedule.sourceURL, fingerprint: hash)
        let key = SpecialScheduleSnapshot.key(now)
        let initial = try XCTUnwrap(store.begin(dates: [schedule.serviceDate], now: now, interval: 0, force: true))
        try store.complete(initial, batch: .init(schedules: [schedule], completedDates: initial.dates, checks: [key: check]), now: now)
        let retry = try XCTUnwrap(store.begin(dates: initial.dates, now: now.addingTimeInterval(3700),
                                              interval: 3600, force: false, background: true))
        return (retry.id, try XCTUnwrap(store.read().days[key]?.knownPDF), hash)
    }

    func testParallelPDFRequiresBothResultsAcrossRelaunch() throws {
        for listingFirst in [true, false] {
            let store = storage()
            let (id, link, hash) = try beginPDFCheck(store)
            let pdf = SpecialScheduleSnapshot.PDFStep.unchanged(hash)
            let revision = try store.read().verificationRevision
            XCTAssertNil(try store.pairPDF(listingFirst ? .listed : pdf, link: link, requestID: id))
            let reopened = SpecialScheduleSnapshotStore(directory: store.directory)
            XCTAssertEqual(try reopened.read().verificationRevision, revision)
            let finish = now.addingTimeInterval(3702)
            XCTAssertNotNil(try reopened.read().widgetStatus(for: now, at: finish))
            let batch = try XCTUnwrap(reopened.pairPDF(listingFirst ? pdf : .listed, link: link, requestID: id))
            XCTAssertTrue(try reopened.complete(.init(id: id, dates: [link.date]), batch: batch, now: finish, changesOnly: true))
            let snapshot = try reopened.read()
            XCTAssertNotEqual(snapshot.verificationRevision, revision)
            XCTAssertNil(snapshot.widgetStatus(for: now, at: finish))
            XCTAssertEqual(snapshot.days[SpecialScheduleSnapshot.key(now)]?.lastSuccessAt, finish)
            XCTAssertEqual(snapshot.schedules(for: [now]), [special(now)])
        }
    }

    func testParallelPDFCannotVerifyDifferentLinkOrSupersedeApp() throws {
        let store = storage()
        let (id, link, hash) = try beginPDFCheck(store)
        XCTAssertNil(try store.pairPDF(.unchanged(hash), link: link, requestID: id))
        let other = SpecialScheduleLink(title: link.title, date: link.date, url: link.url.deletingLastPathComponent().appendingPathComponent("new.pdf"))
        XCTAssertNil(try store.pairPDF(.listed, link: other, requestID: id))
        try publish(store, schedules: [], dates: [link.date], at: now.addingTimeInterval(3800))
        XCTAssertNil(try store.pairPDF(.listed, link: link, requestID: id))
        XCTAssertTrue(try store.read().schedules(for: [now]).isEmpty)
    }

    func testParallelChangedPDFAndFailureKeepPreviousScheduleUntilConfirmed() throws {
        for failed in [true, false] {
            let store = storage()
            let (id, link, _) = try beginPDFCheck(store)
            let corrected = special(now, minute: 5)
            let check = SpecialScheduleCheck(stage: failed ? "PDF parsing failed" : "Parsed",
                detail: "Changed", sourceURL: link.url, fingerprint: PATCOSpecialScheduleLoader.pdfFingerprint(Data("changed".utf8)))
            XCTAssertNil(try store.pairPDF(failed ? .failed(check) : .parsed(corrected, check), link: link, requestID: id))
            XCTAssertEqual(try store.read().schedules(for: [now]), [special(now)])
            let batch = try XCTUnwrap(store.pairPDF(.listed, link: link, requestID: id))
            let end = now.addingTimeInterval(3702)
            try store.complete(.init(id: id, dates: [link.date]), batch: batch, now: end)
            let day = try XCTUnwrap(store.read().days[SpecialScheduleSnapshot.key(now)])
            XCTAssertEqual(day.schedule, failed ? special(now) : corrected)
            XCTAssertEqual(day.lastSuccessAt, failed ? now : end)
            XCTAssertEqual(day.knownPDF == nil, failed)
        }
    }

    func testBackgroundHandoffPersistsAndSupersededPDFCannotReplaceManualResult() throws {
        let store = storage()
        let dates = SpecialScheduleSnapshot.window(now)
        let start = try XCTUnwrap(store.begin(dates: dates, now: now, interval: 3600, force: false, background: true))
        let reopened = SpecialScheduleSnapshotStore(directory: store.directory)
        let request = try JSONDecoder().decode(SpecialScheduleSnapshotStore.Request.self, from: JSONEncoder().encode(start))
        XCTAssertNil(try reopened.begin(dates: dates, now: now.addingTimeInterval(65), interval: 3600,
                                        force: false, background: true))
        let today = dates[1]
        let manual = try XCTUnwrap(reopened.begin(dates: [today], now: now.addingTimeInterval(66),
                                                   interval: 3600, force: true, background: true))
        let current = special(today)
        try reopened.complete(manual, batch: .init(schedules: [current], completedDates: [today]),
                              now: now.addingTimeInterval(67))
        try reopened.complete(request, batch: .init(completedDates: dates), now: now.addingTimeInterval(68))
        let snapshot = try reopened.read()
        XCTAssertEqual(snapshot.days[SpecialScheduleSnapshot.key(today)]?.schedule, current)
        XCTAssertTrue(dates.allSatisfy { snapshot.days[SpecialScheduleSnapshot.key($0)]?.requestID == nil })
    }

    func testAbandonedTransferCanBeRetriedAndReported() throws {
        let store = storage()
        let start = try XCTUnwrap(store.begin(dates: [now], now: now, interval: 3600, force: false, background: true))
        let later = now.addingTimeInterval(100)
        let retry = try XCTUnwrap(store.begin(dates: [now], now: later, interval: 3600, force: false, background: true))
        XCTAssertNotEqual(retry.id, start.id)
        var event = WidgetRefreshHealth.Run(id: UUID(), start: now, kind: "Transfer")
        event.activity = .scheduleStart
        event.transfer = start.id
        event.transferDates = [now]
        XCTAssertEqual(WidgetRefreshHealth.Coverage([event], now: now).pending, 1)
        XCTAssertEqual(WidgetRefreshHealth.Coverage([event], now: later).interrupted, 1)
        var result = event
        result.activity = .scheduleResult
        XCTAssertEqual(WidgetRefreshHealth.Coverage([event, result], now: later).verified, 1)
    }

    func testPDFWarningIsScopedToFailedServiceDate() {
        var snapshot = SpecialScheduleSnapshot()
        let key = SpecialScheduleSnapshot.key(now)
        snapshot.days[key] = .init(lastCheck: .init(stage: "PDF parsing failed", detail: "Invalid row"))
        XCTAssertTrue(snapshot.hasFailedPDF(for: now))
        XCTAssertFalse(snapshot.hasFailedPDF(for: now.addingTimeInterval(86400)))
        snapshot.days[key]?.schedule = special(now)
        XCTAssertTrue(snapshot.hasFailedPDF(for: now))
        snapshot.days[key]?.failed = false
        XCTAssertFalse(snapshot.hasFailedPDF(for: now))
        snapshot.days[key]?.failed = true
        snapshot.days[key]?.lastCheck = .init(stage: "Listing download failed", detail: "Offline")
        XCTAssertFalse(snapshot.hasFailedPDF(for: now), "Do not claim a special PDF exists when the listing is unknown")
    }

    func testForcedDiagnosticCheckReparsesDespiteFreshCache() async throws {
        let store = storage()
        let dates = SpecialScheduleSnapshot.window(now)
        let known = special(now)
        try publish(store, schedules: [known], dates: dates, at: now)
        var fetches = 0
        var publications = 0
        let attempt = now.addingTimeInterval(1)
        let pdf = try Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/2026-12-01.pdf"))
        let link = SpecialScheduleLink(title: "Forced recheck", date: now, url: known.sourceURL)
        func fetch(_ requested: [Date]) async throws -> SpecialScheduleBatch {
            fetches += 1
            let (schedule, check) = try PATCOSpecialScheduleLoader.parseCheckedPDF(data: pdf, link: link)
            return .init(schedules: [schedule], completedDates: requested,
                checks: [SpecialScheduleSnapshot.key(self.now): check])
        }
        _ = await SharedSpecialScheduleCache.refresh(from: now, calendar: calendar, force: false,
            interval: 900, store: store, now: { attempt }, fetch: fetch)
        XCTAssertEqual(fetches, 0, "Normal checks should reuse fresh data")
        for _ in 0..<2 {
            let result = await SharedSpecialScheduleCache.refresh(from: now, calendar: calendar, force: true,
                interval: 900, store: store, now: { attempt }, fetch: fetch, published: { publications += 1 })
            XCTAssertFalse(result.failed)
            XCTAssertEqual(result.schedules.first?.trips.count, 158)
        }
        XCTAssertEqual(fetches, 2, "Each completed forced check must fetch and parse again")
        XCTAssertEqual(publications, 1, "Only the first forced parse changes the timetable")
        let check = try XCTUnwrap(store.read().days[SpecialScheduleSnapshot.key(now)]?.lastCheck)
        XCTAssertEqual(check.reader, "Position-based reader v1")
        XCTAssertEqual(check.fingerprint?.count, 64)
        XCTAssertEqual(check.checkedAt, attempt)
        let failure = await SharedSpecialScheduleCache.refresh(from: now, calendar: calendar, force: true,
            interval: 900, store: store, now: { attempt }, fetch: { _ in
                throw SpecialScheduleCheckFailure(check: .init(stage: "PDF download failed", detail: "Offline"))
            })
        XCTAssertTrue(failure.failed)
        XCTAssertEqual(failure.schedules.first?.trips.count, 158)
        XCTAssertEqual(try store.read().days[SpecialScheduleSnapshot.key(now)]?.lastCheck?.retainedPreviousSchedule, true)
    }

    func testPersistentCheckDetailsSurviveReloadAndIgnoreSupersededResults() throws {
        let store = storage()
        try publish(store, schedules: [special(now)], dates: [now], at: now)
        let key = SpecialScheduleSnapshot.key(now)
        let old = try XCTUnwrap(store.begin(dates: [now], now: now.addingTimeInterval(1), interval: 0, force: true))
        let latest = try XCTUnwrap(store.begin(dates: [now], now: now.addingTimeInterval(2), interval: 0, force: true))
        let evidence = SpecialScheduleCheck(stage: "PDF parsing failed", detail: "Missing station cell",
            sourceURL: URL(string: "https://example.com/today.pdf"), fingerprint: String(repeating: "a", count: 64),
            reader: "Position-based reader v1", page: 1, direction: "Westbound", row: 3, station: "ASHLAND", text: "4:30A")
        try store.complete(latest, batch: .init(failedDates: [now], checks: [key: evidence]), now: now.addingTimeInterval(3))
        XCTAssertFalse(try store.complete(old, batch: .init(completedDates: [now]), now: now.addingTimeInterval(4)))
        let reloaded = try SpecialScheduleSnapshotStore(directory: store.directory).read()
        let check = try XCTUnwrap(reloaded.days[key]?.lastCheck)
        XCTAssertEqual(check.fingerprint, evidence.fingerprint)
        XCTAssertEqual(check.station, "ASHLAND")
        XCTAssertEqual(check.retainedPreviousSchedule, true)
        XCTAssertEqual(check.checkedAt, now.addingTimeInterval(3))
        XCTAssertEqual(reloaded.schedules(for: [now]), [special(now)])
        XCTAssertTrue(reloaded.schedules(for: [now.addingTimeInterval(86400)]).isEmpty)
        let retry = try XCTUnwrap(store.begin(dates: [now], now: now.addingTimeInterval(5), interval: 0, force: true))
        XCTAssertEqual(try store.read().days[key]?.lastCheck, check, "An in-progress attempt must not erase the last completed result")
        try store.complete(retry, batch: .init(completedDates: [now], checks: [key: .init(stage: "No special schedule listed", detail: "No PDF listed")]), now: now.addingTimeInterval(6))
        XCTAssertEqual(try store.read().days[key]?.lastCheck?.retainedPreviousSchedule, false)
        XCTAssertNil(try store.read().days[key]?.lastCheck?.fingerprint)
    }

    func testLegacyDayDecodesWithoutCheckDetails() throws {
        let data = Data(#"{"failed":true,"failures":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SpecialScheduleSnapshot.Day.self, from: data).lastCheck)
    }

    func testListingFailureIsPersistedForEveryRequestedDate() async throws {
        let store = storage()
        let result = await SharedSpecialScheduleCache.refresh(from: now, calendar: calendar, force: true,
            interval: 0, store: store, now: { self.now }, fetch: { _ in
                throw SpecialScheduleCheckFailure(check: .init(stage: "Listing download failed", detail: "HTTP 503",
                    sourceURL: URL(string: "https://example.com/schedules")))
            })
        XCTAssertTrue(result.failed)
        let snapshot = try store.read()
        for date in SpecialScheduleSnapshot.window(now) {
            let day = try XCTUnwrap(snapshot.days[SpecialScheduleSnapshot.key(date)])
            XCTAssertEqual(day.lastCheck?.stage, "Listing download failed")
            XCTAssertEqual(day.lastCheck?.detail, "HTTP 503")
            XCTAssertNil(day.lastCheck?.fingerprint, "No PDF was downloaded")
            XCTAssertNil(day.requestID)
        }
    }

    func testPDFRejectionRetainsOnlyPreviouslyVerifiedDate() throws {
        let store = storage()
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: now))
        let known = special(now)
        try publish(store, schedules: [known], dates: [now], at: now)
        let attempt = now.addingTimeInterval(60)
        let request = try XCTUnwrap(store.begin(dates: [now, tomorrow], now: attempt, interval: 900, force: true))
        try store.complete(request, batch: .init(failedDates: [now, tomorrow]), now: attempt)
        let snapshot = try store.read()
        XCTAssertEqual(snapshot.schedules(for: [now]), [known])
        XCTAssertTrue(snapshot.schedules(for: [tomorrow]).isEmpty)
        XCTAssertEqual(snapshot.days[SpecialScheduleSnapshot.key(now)]?.lastSuccessAt, now)
        XCTAssertEqual(snapshot.days[SpecialScheduleSnapshot.key(now)]?.failed, true)
        XCTAssertEqual(snapshot.days[SpecialScheduleSnapshot.key(tomorrow)]?.failed, true)
    }

    func testRetentionPreservesOvernightAndPendingChecksAndCapsHistory() throws {
        var snapshot = SpecialScheduleSnapshot()
        for offset in -180...180 {
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: now))
            snapshot.days[SpecialScheduleSnapshot.key(date)] = .init(schedule: special(date), lastSuccessAt: now, failed: false)
        }
        let distant = try XCTUnwrap(calendar.date(byAdding: .day, value: 100, to: now))
        let key = SpecialScheduleSnapshot.key(distant)
        snapshot.days[key]?.requestID = UUID()
        snapshot.days[key]?.lastAttemptAt = now
        let window = SpecialScheduleSnapshot.window(now)
        try snapshot.prune(at: now, protecting: window)
        XCTAssertLessThanOrEqual(snapshot.days.count, SpecialScheduleSnapshot.maximumDays)
        XCTAssertEqual(snapshot.schedules(for: window).count, 3)
        XCTAssertNotNil(snapshot.days[key], "An in-flight requested date must survive pruning")
        try snapshot.prune(at: now.addingTimeInterval(1801), protecting: window)
        XCTAssertNil(snapshot.days[key], "Abandoned requests must not retain distant dates indefinitely")
    }

    func testOversizedScheduleFileIsRejectedWithoutOverwrite() throws {
        let store = storage()
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let file = store.directory.appendingPathComponent("special-schedules.json")
        let oversized = Data(repeating: 32, count: SpecialScheduleSnapshotStore.maximumBytes + 1)
        try oversized.write(to: file)
        XCTAssertThrowsError(try store.read())
        XCTAssertThrowsError(try store.begin(dates: [now], now: now, interval: 900, force: true))
        XCTAssertEqual(try Data(contentsOf: file), oversized)
    }

    func testExtremeCachedTravelValuesAreRejected() throws {
        XCTAssertNil(SharedCacheValidation.travelMinutes(seconds: .infinity))
        XCTAssertNil(SharedCacheValidation.travelMinutes(seconds: .nan))
        XCTAssertNil(SharedCacheValidation.travelMinutes(seconds: Double.greatestFiniteMagnitude))
        XCTAssertFalse(SharedCacheValidation.date(Date(timeIntervalSince1970: 1e100)))
        for minutes in [Int.min, -1, Int.max, 1441] {
            let estimate = SharedTravelTimeEstimateCache.Estimate(originId: "2", sourceLatitude: 39,
                sourceLongitude: -75, minutes: minutes, fetchedAt: now)
            XCTAssertFalse(estimate.hasValidValues)
        }
        XCTAssertFalse(SharedCurrentLocationCache.Snapshot(latitude: 900, longitude: -75,
            horizontalAccuracy: 5, timestamp: now).hasValidValues)
        XCTAssertEqual(SharedCacheValidation.travelMinutes(seconds: 121), 3)

        let root = storage().directory
        let feed = try PATCOFeedCache.decodeValidatedFeed(Data(contentsOf: URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let schedule = PATCOScheduleStore(feed: feed)
        let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "2", destinationId: "14",
            manual: true, now: now, directory: root))
        let snapshot = try XCTUnwrap(SharedTripState.update(store: schedule, routeRevision: route.revision,
            location: nil, now: now, directory: root, specialSchedules: [special(now)])?.snapshot)
        let departure = try XCTUnwrap(snapshot.departures.first)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        let guidance = SharedTripState.Guidance(location: .init(latitude: departure.origin.latitude + 0.01,
            longitude: departure.origin.longitude, horizontalAccuracy: 5, timestamp: now),
            mode: .walking, travelMinutes: Int.max, estimateSource: "Maps estimate", estimateFetchedAt: now)
        object["guidance"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(guidance))
        let bytes = try JSONSerialization.data(withJSONObject: object)
        let invalid = try JSONDecoder().decode(SharedTripState.Snapshot.self, from: bytes)
        XCTAssertNil(invalid.catchResult(for: departure, at: now, enforceOneHourLimit: false))
        try bytes.write(to: root.appendingPathComponent("trip-state.json"), options: .atomic)
        XCTAssertNil(SharedTripState.current(directory: root), "Valid JSON with invalid guidance must be rejected")
    }

    @MainActor
    func testBlockedWriteQueueLeavesMainActorResponsive() async throws {
        let started = expectation(description: "Background write started")
        let release = DispatchSemaphore(value: 0)
        let task = Task {
            try await SpecialScheduleSnapshotStore.enqueueWrite {
                XCTAssertFalse(Thread.isMainThread)
                started.fulfill()
                return release.wait(timeout: .now() + 5) == .success
            }
        }
        defer { release.signal() }
        await fulfillment(of: [started], timeout: 2)
        // This continuation must execute while the worker is still blocked.
        XCTAssertTrue(Thread.isMainThread)
        release.signal()
        let releasedByMainActor = try await task.value
        XCTAssertTrue(releasedByMainActor)
    }

    @MainActor
    func testContendedCacheLockReturnsFailureAndRecoversOnBackgroundQueue() async throws {
        let store = storage()
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let descriptor = open(store.directory.appendingPathComponent("special-schedules.lock").path,
                              O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        defer { flock(descriptor, LOCK_UN) }
        do {
            _ = try await store.beginAsync(dates: [now], now: now, interval: 900, force: true)
            XCTFail("A busy lock must return an error, not publish a write")
        } catch {
            XCTAssertTrue(Thread.isMainThread)
        }
        XCTAssertEqual(flock(descriptor, LOCK_UN), 0)
        let request = try await store.beginAsync(dates: [now], now: now, interval: 900, force: true)
        let accepted = try await store.completeAsync(XCTUnwrap(request),
            batch: .init(completedDates: [now]), now: now)
        XCTAssertTrue(accepted)
        XCTAssertEqual(try store.read().days[SpecialScheduleSnapshot.key(now)]?.failed, false)
    }

    private let now = ISO8601DateFormatter().date(from: "2026-11-21T12:00:00Z")!
    private var calendar: Calendar { PATCOClock.calendar }

    private func storage() -> SpecialScheduleSnapshotStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return .init(directory: root)
    }

    private func special(_ date: Date, minute: Int = 0) -> PATCOSpecialSchedule {
        .init(title: "Special service", serviceDate: calendar.startOfDay(for: date),
            sourceURL: URL(string: "https://www.ridepatco.org/schedules/same.pdf")!,
            trips: [0, 1].map { direction in
                .init(directionId: direction, stopTimes: (0..<14).map {
                    String(format: "10:%02d:00", minute + $0 * 2)
                })
            })
    }

    private func publish(_ store: SpecialScheduleSnapshotStore, schedules: [PATCOSpecialSchedule],
                         dates: [Date], at date: Date) throws {
        let request = try XCTUnwrap(store.begin(dates: dates, now: date, interval: 3600, force: true))
        XCTAssertTrue(try store.complete(request, batch: .init(schedules: schedules, completedDates: dates), now: date))
    }

    func testSameURLCorrectionChangesRevisionAndWithdrawalClearsOnlyVerifiedDate() throws {
        let store = storage()
        let dates = SpecialScheduleSnapshot.window(now)
        try publish(store, schedules: [special(dates[0]), special(dates[1])], dates: dates, at: now)
        let old = try store.read()
        XCTAssertEqual(old.schedules(for: dates).count, 2, "Same URL on different dates must not be deduplicated away")
        try publish(store, schedules: [special(dates[1], minute: 5)], dates: [dates[1]], at: now.addingTimeInterval(1))
        let revised = try store.read()
        XCTAssertNotEqual(old.revision, revised.revision)
        XCTAssertEqual(revised.days[SpecialScheduleSnapshot.key(dates[0])]?.schedule, special(dates[0]))
        try publish(store, schedules: [], dates: [dates[1]], at: now.addingTimeInterval(2))
        let withdrawn = try store.read()
        XCTAssertNil(withdrawn.days[SpecialScheduleSnapshot.key(dates[1])]?.schedule)
        XCTAssertTrue(withdrawn.isVerified(for: now, at: now.addingTimeInterval(2)))
        XCTAssertNotEqual(revised.revision, withdrawn.revision)
    }

    func testFailureDoesNotAdvanceSuccessAndRetriesBeforeNormalInterval() async throws {
        let store = storage()
        let dates = SpecialScheduleSnapshot.window(now)
        try publish(store, schedules: [special(now)], dates: dates, at: now)
        let attempt = now.addingTimeInterval(10)
        var publications = 0
        let result = await SharedSpecialScheduleCache.refresh(from: now, calendar: calendar, force: true,
            interval: 3600, store: store, now: { attempt }, fetch: { _ in throw URLError(.notConnectedToInternet) },
            published: { publications += 1 })
        XCTAssertEqual(publications, 0, "A failure ten seconds after verification does not change the warning")
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.lastChecked, now)
        XCTAssertEqual(result.schedules, [special(now)])
        XCTAssertFalse(try store.read().isVerified(for: now, at: attempt))
        XCTAssertNil(try store.begin(dates: dates, now: attempt.addingTimeInterval(59), interval: 3600, force: false))
        XCTAssertNotNil(try store.begin(dates: dates, now: attempt.addingTimeInterval(60), interval: 3600, force: false))
    }

    func testEmptyCacheFailureIsNotVerifiedRegularService() async throws {
        let store = storage()
        let failed = await SharedSpecialScheduleCache.refresh(from: now, calendar: calendar, force: false,
            interval: 900, store: store, now: { self.now }, fetch: { _ in throw URLError(.timedOut) })
        XCTAssertTrue(failed.failed)
        XCTAssertNil(failed.lastChecked)
        XCTAssertTrue(failed.schedules.isEmpty)
        XCTAssertFalse(try store.read().isVerified(for: now, at: now))
        let recoveredAt = now.addingTimeInterval(60)
        let recovered = await SharedSpecialScheduleCache.refresh(from: now, calendar: calendar, force: false,
            interval: 900, store: store, now: { recoveredAt }, fetch: { .init(completedDates: $0) })
        XCTAssertFalse(recovered.failed)
        XCTAssertEqual(recovered.lastChecked, recoveredAt)
        XCTAssertTrue(try store.read().isVerified(for: now, at: recoveredAt))
    }

    func testSeparateWritersCannotOverwriteNewerResultsOrLoseOtherDates() throws {
        let app = storage()
        let widget = SpecialScheduleSnapshotStore(directory: app.directory)
        let dates = SpecialScheduleSnapshot.window(now)
        let slow = try XCTUnwrap(app.begin(dates: dates, now: now, interval: 3600, force: true))
        let fast = try XCTUnwrap(widget.begin(dates: [dates[1]], now: now.addingTimeInterval(1), interval: 900, force: true))
        try widget.complete(fast, batch: .init(schedules: [special(dates[1], minute: 5)], completedDates: [dates[1]]), now: now.addingTimeInterval(2))
        try app.complete(slow, batch: .init(schedules: dates.map { special($0) }, completedDates: dates), now: now.addingTimeInterval(3))
        let snapshot = try widget.read()
        XCTAssertEqual(snapshot.days[SpecialScheduleSnapshot.key(dates[1])]?.schedule, special(dates[1], minute: 5))
        XCTAssertEqual(snapshot.schedules(for: dates).count, 3)
        XCTAssertFalse(try app.complete(slow, batch: .init(failedDates: dates), now: now.addingTimeInterval(4)),
                       "Repeated completion must not undo verification")
    }

    func testCachedYesterdayIsRecheckedAndPartialFailureKeepsItsData() async throws {
        let store = storage()
        let dates = SpecialScheduleSnapshot.window(now)
        try publish(store, schedules: dates.map { special($0) }, dates: dates, at: now.addingTimeInterval(-3600))
        let result = await SharedSpecialScheduleCache.refresh(from: now, calendar: calendar, force: false,
            interval: 900, store: store, now: { self.now }, fetch: { requested in
                XCTAssertEqual(requested, dates)
                return .init(schedules: [self.special(dates[0], minute: 5), self.special(dates[1], minute: 5)],
                             completedDates: Array(dates.prefix(2)), failedDates: [dates[2]])
            })
        XCTAssertTrue(result.failed)
        XCTAssertFalse(result.selectedDateFailed)
        let snapshot = try store.read()
        XCTAssertEqual(snapshot.days[SpecialScheduleSnapshot.key(dates[0])]?.schedule, special(dates[0], minute: 5))
        XCTAssertEqual(snapshot.days[SpecialScheduleSnapshot.key(dates[2])]?.schedule, special(dates[2]))
        XCTAssertTrue(snapshot.isVerified(for: now, at: now))
    }

    func testOvernightVerificationExpiresAndFutureWidgetEntriesWarn() throws {
        let store = storage()
        let midnight = calendar.startOfDay(for: now)
        let dates = SpecialScheduleSnapshot.window(midnight)
        try publish(store, schedules: [special(dates[0])], dates: dates, at: midnight)
        let snapshot = try store.read()
        XCTAssertTrue(snapshot.isVerified(for: midnight, at: midnight.addingTimeInterval(3599)))
        XCTAssertFalse(snapshot.isVerified(for: midnight, at: midnight.addingTimeInterval(3600)))
        XCTAssertEqual(Set(snapshot.verificationExpirations(after: midnight)),
                       [midnight.addingTimeInterval(3600)])
        XCTAssertEqual(snapshot.nextCheck(after: midnight), midnight.addingTimeInterval(1800))
    }

    func testWidgetStatusStaysQuietUntilSubstantiallyOverdue() throws {
        let store = storage()
        try publish(store, schedules: [], dates: SpecialScheduleSnapshot.window(now), at: now)
        let snapshot = try store.read()
        for age in [0.0, 3599] {
            XCTAssertNil(snapshot.widgetStatus(for: now, at: now.addingTimeInterval(age)))
        }
        let warning = try XCTUnwrap(snapshot.widgetStatus(for: now, at: now.addingTimeInterval(3600)))
        XCTAssertTrue(warning.hasPrefix("Schedule last checked at "))
        XCTAssertFalse(warning.contains("pending"))
    }

    func testAppliedSpecialScheduleDistinguishesOverdueFromFailed() throws {
        let store = storage()
        try publish(store, schedules: [special(now)], dates: [now], at: now)
        var snapshot = try store.read()
        XCTAssertTrue(snapshot.widgetStatus(for: now, at: now.addingTimeInterval(14400))?.hasPrefix("Schedule last checked") == true)
        let key = SpecialScheduleSnapshot.key(now)
        snapshot.days[key]?.failed = true
        snapshot.days[key]?.lastCheck = .init(stage: "PDF parsing failed", detail: "Unreadable update",
            sourceURL: URL(string: "https://www.drpa.org/PATCOschedules/test.pdf"))
        XCTAssertTrue(snapshot.widgetStatus(for: now, at: now.addingTimeInterval(14400))?.hasPrefix("Check failed") == true)
        XCTAssertNil(snapshot.unappliedPDFURL(for: now))
    }

    func testUnchangedScheduleReloadsWhenWarningClears() throws {
        let store = storage()
        try publish(store, schedules: [], dates: [now], at: now)
        for age in [1800.0, 5400] {
            let date = now.addingTimeInterval(age)
            let request = try XCTUnwrap(store.begin(dates: [now], now: date, interval: 3600, force: true))
            let reload = try store.complete(request, batch: .init(completedDates: [now]), now: date, changesOnly: true)
            XCTAssertEqual(reload, age == 5400)
            XCTAssertNil(try store.read().widgetStatus(for: now, at: date))
        }
    }

    func testUnappliedPDFWarnsOnlyForItsServiceDayAndLinksToSource() {
        var snapshot = SpecialScheduleSnapshot()
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        let url = URL(string: "https://www.drpa.org/PATCOschedules/test.pdf")!
        snapshot.days[SpecialScheduleSnapshot.key(yesterday)] = .init(
            lastCheck: .init(stage: "PDF parsing failed", detail: "Unreadable table", sourceURL: url))
        snapshot.days[SpecialScheduleSnapshot.key(now)] = .init(lastSuccessAt: now, failed: false)
        XCTAssertNil(snapshot.widgetStatus(for: now, at: now))
        XCTAssertNil(snapshot.unappliedPDFURL(for: now))
        XCTAssertEqual(snapshot.widgetStatus(for: yesterday, at: now), "Special schedule not applied")
        XCTAssertEqual(snapshot.unappliedPDFURL(for: yesterday), url)
    }

    func testWidgetRecentVerificationStaysQuietAfterFailedOrStalledRecheck() throws {
        let store = storage()
        let dates = SpecialScheduleSnapshot.window(now)
        try publish(store, schedules: [], dates: dates, at: now)
        let attempt = now.addingTimeInterval(60)
        let request = try XCTUnwrap(store.begin(dates: dates, now: attempt, interval: 3600, force: true))
        XCTAssertNil(try store.read().widgetStatus(for: now, at: attempt))
        let pending = try store.read()
        let pendingRevision = pending.verificationRevision
        for age in [4.0, 30, 89] {
            XCTAssertNil(pending.widgetStatus(for: now, at: attempt.addingTimeInterval(age)))
        }
        XCTAssertNil(pending.widgetStatus(for: now, at: attempt.addingTimeInterval(90)))
        XCTAssertTrue(pending.verificationExpirations(after: attempt).contains(attempt.addingTimeInterval(90)))
        try store.complete(request, batch: .init(failedDates: dates), now: attempt)
        XCTAssertNil(try store.read().widgetStatus(for: now, at: attempt))
        XCTAssertTrue(try store.read().widgetStatus(for: now, at: now.addingTimeInterval(3600))?.hasPrefix("Check failed") == true)
        try publish(store, schedules: [], dates: dates, at: attempt.addingTimeInterval(60))
        XCTAssertNotEqual(try store.read().verificationRevision, pendingRevision,
                          "Completion must invalidate pending widget status even when timetable contents do not change")
        XCTAssertEqual(try store.read().revision, pending.revision)
        XCTAssertNil(try store.read().widgetStatus(for: now, at: attempt.addingTimeInterval(60)))
    }

    func testWidgetMissingVerificationNeverInventsLastCheck() {
        var snapshot = SpecialScheduleSnapshot()
        XCTAssertEqual(snapshot.widgetStatus(for: now, at: now), "Schedule not verified")
        for date in SpecialScheduleSnapshot.window(now) {
            snapshot.days[SpecialScheduleSnapshot.key(date)] = .init(lastSuccessAt: now.addingTimeInterval(60), failed: false)
        }
        XCTAssertEqual(snapshot.widgetStatus(for: now, at: now), "Schedule not verified")
    }

    func testAppUsesWidgetVerificationStatusWithoutDuplicateWarning() throws {
        let source = try String(contentsOfFile: "NextPATCOTrain/HomeDeparturesSection.swift", encoding: .utf8)
        XCTAssertTrue(source.contains(".widgetStatus(for: model.schedule.selectedScheduleDate, at: now)"))
        XCTAssertTrue(source.contains("Label(scheduleStatus, systemImage: \"exclamationmark.triangle\")"))
        XCTAssertFalse(source.contains("Schedule changes unverified"))
        XCTAssertFalse(source.contains("Schedule changes for this date could not be verified"))
        XCTAssertFalse(source.contains(".isVerified(for:"))
        XCTAssertTrue(source.contains("model.schedule.store.loadError == nil"))
        XCTAssertTrue(source.contains("model.schedule.store.feed?.isExpired() == false"))
    }

    func testInterruptedRequestAndCancellationNeverClaimSuccess() async throws {
        let store = storage()
        let dates = SpecialScheduleSnapshot.window(now)
        _ = try store.begin(dates: dates, now: now, interval: 3600, force: false)
        let reopened = SpecialScheduleSnapshotStore(directory: store.directory)
        XCTAssertFalse(try reopened.read().isVerified(for: now, at: now))
        let result = await SharedSpecialScheduleCache.refresh(from: now, calendar: calendar, force: false,
            interval: 3600, store: reopened, now: { self.now.addingTimeInterval(60) }, fetch: { _ in throw CancellationError() })
        XCTAssertTrue(result.failed)
        XCTAssertNil(result.lastChecked)
        XCTAssertNotNil(try reopened.begin(dates: dates, now: now.addingTimeInterval(120), interval: 3600, force: false))
    }

    func testLegacyMigrationKeepsDataButRequiresFreshVerification() throws {
        let suite = "schedule-migration-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(5, forKey: "specialScheduleParserVersion")
        defaults.set(try JSONEncoder().encode([special(now)]), forKey: "cachedSpecialSchedules")
        let root = storage().directory
        let store = SpecialScheduleSnapshotStore(directory: root, legacyDefaults: defaults)
        XCTAssertEqual(try store.read().schedules(for: [now]), [special(now)])
        XCTAssertFalse(try store.read().isVerified(for: now, at: now))
        try publish(store, schedules: [], dates: SpecialScheduleSnapshot.window(now), at: now)
        XCTAssertTrue(try store.read().schedules(for: [now]).isEmpty, "Legacy data must not resurrect a withdrawn PDF")
    }

    func testCorruptSnapshotCannotOverwritePreviouslyStoredBytes() throws {
        let store = storage()
        try publish(store, schedules: [], dates: [now], at: now)
        let file = store.directory.appendingPathComponent("special-schedules.json")
        let damaged = Data("incomplete".utf8)
        try damaged.write(to: file)
        XCTAssertThrowsError(try store.begin(dates: [now], now: now, interval: 900, force: true))
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }

    func testAppAndBothWidgetSelectionsUseNewRevisionAndRejectLatePreparation() throws {
        let cache = storage()
        let routeRoot = storage().directory
        let feed = try PATCOFeedCache.decodeValidatedFeed(Data(contentsOf: URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let store = PATCOScheduleStore(feed: feed)
        let route = try XCTUnwrap(SharedRouteCoordinator.commit(originId: "2", destinationId: "14", manual: true, now: now, directory: routeRoot))
        try publish(cache, schedules: [special(now)], dates: SpecialScheduleSnapshot.window(now), at: now)
        func prepare(_ date: Date, beforeCommit: () -> Void = {}) -> SharedTripState.Update? {
            SharedTripState.update(store: store, routeRevision: route.revision, location: nil,
                now: date, directory: routeRoot, scheduleStore: cache, beforeCommit: beforeCommit)
        }
        let original = try XCTUnwrap(prepare(now))
        let late = prepare(now.addingTimeInterval(1)) {
            try! self.publish(cache, schedules: [self.special(self.now, minute: 5)],
                              dates: [self.now], at: self.now.addingTimeInterval(2))
        }
        XCTAssertNil(late)
        XCTAssertNil(SharedTripState.current(directory: routeRoot, scheduleStore: cache))
        let updated = try XCTUnwrap(prepare(now.addingTimeInterval(3)))
        XCTAssertTrue(updated.shouldReloadWidgets)
        XCTAssertNotEqual(original.snapshot.specialScheduleRevision, updated.snapshot.specialScheduleRevision)
        let authoritative = try cache.read()
        store.applySpecialSchedules(authoritative.schedules(for: SpecialScheduleSnapshot.window(now)))
        let app = store.departures(from: try XCTUnwrap(store.station(for: "2")),
            to: try XCTUnwrap(store.station(for: "14")), after: now.addingTimeInterval(3), limit: 500).filter { !$0.isRemovedBySpecialSchedule }
        let shared = updated.snapshot.upcoming(at: now.addingTimeInterval(3))
        XCTAssertFalse(shared.isEmpty)
        XCTAssertEqual(app.map(\.departureDate), shared.map(\.departureDate))
        XCTAssertEqual(WidgetDepartureSelection.select(shared, limit: 5).prefix(3).map(\.departureDate),
                       WidgetDepartureSelection.select(shared, limit: 3).map(\.departureDate))
    }
}
