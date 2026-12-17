import Foundation
import CryptoKit

enum SpecialScheduleRefreshPolicy {
    static let widgetInterval: TimeInterval = 60 * 60
    static func widgetCheckInterval(for date: Date, now: Date) -> TimeInterval {
        PATCOClock.calendar.isDate(date, inSameDayAs: now) ? 30 * 60 : widgetInterval
    }
    static let todayAppInterval: TimeInterval = 15 * 60

    static func appInterval(for date: Date, calendar: Calendar, now: Date = Date()) -> TimeInterval {
        calendar.isDate(date, inSameDayAs: now) ? todayAppInterval : widgetInterval
    }

    static func isRecent(_ lastCheck: Date?, now: Date, interval: TimeInterval) -> Bool {
        guard let lastCheck else { return false }
        return (0..<interval).contains(now.timeIntervalSince(lastCheck))
    }
}

struct SpecialScheduleCheck: Codable, Sendable, Equatable {
    var stage: String
    var detail: String
    var sourceURL: URL?
    var fingerprint: String?
    var pdfETag: String?

    static func strongETag(_ value: String?) -> String? {
        guard let value, value.count >= 2, value.first == "\"", value.last == "\"",
              value.dropFirst().dropLast().utf8.allSatisfy({ $0 == 33 || (35...126).contains($0) })
        else { return nil }
        return value
    }
    var reader: String?
    var page: Int?
    var direction: String?
    var row: Int?
    var station: String?
    var text: String?
    var checkedAt: Date?
    var retainedPreviousSchedule: Bool?
}

struct SpecialScheduleCheckFailure: LocalizedError {
    let check: SpecialScheduleCheck
    var errorDescription: String? { check.detail }
}

struct SpecialScheduleBatch: Sendable {
    var schedules: [PATCOSpecialSchedule] = []
    var completedDates: [Date] = []
    var failedDates: [Date] = []
    var checks: [String: SpecialScheduleCheck] = [:]

    func failed(on date: Date, calendar: Calendar) -> Bool {
        failedDates.contains { calendar.isDate($0, inSameDayAs: date) }
    }
}

/// One atomic file contains both timetable data and evidence that each day was checked.
struct SpecialScheduleSnapshot: Codable {
    // Seven past days, today, fourteen future days, plus two spare records.
    static let maximumDays = 24
    // Either background callback may arrive first, even across extension launches.
    enum PDFStep: Codable, Sendable, Equatable {
        case listed
        case unchanged(String)
        case validated(String, String?)
        case parsed(PATCOSpecialSchedule, SpecialScheduleCheck)
        case failed(SpecialScheduleCheck)
    }

    struct Day: Codable, Equatable {
        var schedule: PATCOSpecialSchedule?
        var requestID: UUID?
        var backgroundRequest: Bool?
        var pendingPDF: PDFStep?
        var lastAttemptAt: Date?
        var lastSuccessAt: Date?
        var failed = true
        var failures = 0
        var lastCheck: SpecialScheduleCheck?

        var knownPDF: SpecialScheduleLink? {
            guard let schedule, let lastCheck, let lastSuccessAt,
                  lastCheck.checkedAt == lastSuccessAt, lastCheck.stage == "Parsed",
                  lastCheck.sourceURL == schedule.sourceURL, lastCheck.fingerprint?.count == 64,
                  lastCheck.retainedPreviousSchedule != true else { return nil }
            return SpecialScheduleLink(title: schedule.title, date: schedule.serviceDate, url: schedule.sourceURL)
        }

        func retryDate(interval: TimeInterval) -> Date? {
            if failed {
                return lastAttemptAt?.addingTimeInterval(min(300, 60 * Double(max(1, failures))))
            }
            return lastSuccessAt?.addingTimeInterval(interval)
        }

        func isVerified(at now: Date) -> Bool {
            !failed && SpecialScheduleRefreshPolicy.isRecent(lastSuccessAt, now: now,
                interval: SpecialScheduleRefreshPolicy.widgetInterval)
        }
    }

    var schema = 1
    var parserVersion = 5
    var days: [String: Day] = [:]

    mutating func prune(at now: Date, protecting dates: [Date]) throws {
        let calendar = PATCOClock.calendar
        guard SharedCacheValidation.date(now), dates.allSatisfy(SharedCacheValidation.date),
              let earliest = calendar.date(byAdding: .day, value: -7, to: now),
              let latest = calendar.date(byAdding: .day, value: 14, to: now) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var protected = Set(dates.map { Self.key($0) })
        for (key, day) in days where day.requestID != nil {
            if let attempt = day.lastAttemptAt, (0..<1800).contains(now.timeIntervalSince(attempt)) {
                protected.insert(key)
            }
        }
        guard protected.count <= Self.maximumDays else { throw CocoaError(.fileWriteOutOfSpace) }
        let lower = Self.key(earliest)
        let upper = Self.key(latest)
        let others = days.keys.filter { !protected.contains($0) && $0 >= lower && $0 <= upper }.sorted()
        let retained = protected.union(others.prefix(Self.maximumDays - protected.count))
        days = days.filter { retained.contains($0.key) }
    }

    static func key(_ date: Date, calendar: Calendar = PATCOClock.calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", parts.year!, parts.month!, parts.day!)
    }

    static func window(_ date: Date, calendar: Calendar = PATCOClock.calendar) -> [Date] {
        (-1...1).compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: date)) }
    }

    var revision: String {
        let schedules = days.keys.sorted().compactMap { days[$0]?.schedule }
        return Self.digest(schedules)
    }

    var verificationRevision: String {
        // A partial transfer does not change the timetable or its warning.
        var visible = self
        for (key, day) in days where day.pendingPDF != nil {
            visible.days[key]?.pendingPDF = nil
        }
        return Self.digest(visible)
    }

    static func digest<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return "unreadable" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func schedules(for dates: [Date], calendar: Calendar = PATCOClock.calendar) -> [PATCOSpecialSchedule] {
        dates.compactMap { days[Self.key($0, calendar: calendar)]?.schedule }
    }

    func hasFailedPDF(for date: Date) -> Bool {
        guard let day = days[Self.key(date)], day.failed, let check = day.lastCheck else { return false }
        return check.stage == "PDF parsing failed" || check.stage == "PDF download failed" || check.stage == "PDF check failed"
    }

    func isVerified(for date: Date, at now: Date) -> Bool {
        // A civil day's early trains can belong to yesterday's service day.
        Self.window(date).prefix(2).allSatisfy { days[Self.key($0)]?.isVerified(at: now) == true }
    }

    func nextCheck(after now: Date) -> Date {
        let dates = Self.window(now).map { date in
            days[Self.key(date)]?.retryDate(interval: SpecialScheduleRefreshPolicy.widgetCheckInterval(for: date, now: now)) ?? now
        }
        return max(now.addingTimeInterval(60), dates.min() ?? now)
    }

    static let widgetWarningAge = SpecialScheduleRefreshPolicy.widgetInterval
    // Allow the listing and up to three PDFs time to finish after the UI stops waiting.
    static let checkWarningDelay: TimeInterval = 90

    func verificationState(for date: Date, at now: Date) -> String {
        guard let day = days[Self.key(date)] else { return "Not checked" }
        if day.requestID != nil {
            if let start = day.lastAttemptAt, now.timeIntervalSince(start) >= Self.checkWarningDelay {
                return "Check delayed"
            }
            return "Checking"
        }
        if day.failed, day.lastCheck != nil { return "Check failed" }
        guard let success = day.lastSuccessAt, success <= now else { return "Not checked" }
        return now.timeIntervalSince(success) >= Self.widgetWarningAge ? "Check overdue" : "Verified"
    }

    func widgetStatus(for date: Date, at now: Date) -> String? {
        if unappliedPDFURL(for: date) != nil { return "Special schedule not applied" }
        let day = days[Self.key(date)]
        let failed = day?.failed == true && day?.requestID == nil && day?.lastCheck != nil
        guard let checked = day?.lastSuccessAt, checked <= now else {
            return failed ? "Schedule check failed" : "Schedule not verified"
        }
        guard now.timeIntervalSince(checked) >= Self.widgetWarningAge else { return nil }
        let time = PATCOClock.timeText(checked, relativeTo: now)
        return failed ? "Check failed. Last verified at \(time)" : "Schedule last checked at \(time)"
    }

    func unappliedPDFURL(for date: Date) -> URL? {
        guard let day = days[Self.key(date)], day.schedule == nil,
              hasFailedPDF(for: date) else { return nil }
        return day.lastCheck?.sourceURL
    }

    func verificationExpirations(after now: Date) -> [Date] {
        days.values.flatMap { day -> [Date] in
            let pending = day.requestID == nil ? [] : day.lastAttemptAt.map {
                [$0.addingTimeInterval(Self.checkWarningDelay)]
            } ?? []
            guard let checked = day.lastSuccessAt else { return pending }
            return pending + [checked.addingTimeInterval(Self.widgetWarningAge)]
        }
            .filter { $0 > now && $0 < now.addingTimeInterval(24 * 3600) }
    }
}

// Copies share only filesystem paths and thread-safe UserDefaults; mutations use file coordination.
struct SpecialScheduleSnapshotStore: @unchecked Sendable {
    static let maximumBytes = 4 * 1024 * 1024
    private static let writeQueue = DispatchQueue(label: "com.rhome.patconext.special-schedule-writes", qos: .utility)

    // Suspend the caller rather than synchronously waiting for file coordination.
    static func enqueueWrite<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            writeQueue.async {
                dispatchPrecondition(condition: .notOnQueue(.main))
                continuation.resume(with: Result { try operation() })
            }
        }
    }

    func beginAsync(dates: [Date], now: Date, interval: TimeInterval, force: Bool) async throws -> Request? {
        try await Self.enqueueWrite { try begin(dates: dates, now: now, interval: interval, force: force) }
    }

    func completeAsync(_ request: Request, batch: SpecialScheduleBatch, now: Date, changesOnly: Bool = false) async throws -> Bool {
        try await Self.enqueueWrite { try complete(request, batch: batch, now: now, changesOnly: changesOnly) }
    }

    static var shared: Self {
        let suite = "group.com.rhome.patconext"
        let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suite)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PATCO")
        return .init(directory: root, legacyDefaults: UserDefaults(suiteName: suite))
    }

    let directory: URL
    var legacyDefaults: UserDefaults? = nil
    private var file: URL { directory.appendingPathComponent("special-schedules.json") }

    func read() throws -> SpecialScheduleSnapshot {
        guard FileManager.default.fileExists(atPath: file.path) else {
            var snapshot = SpecialScheduleSnapshot()
            // Migrated schedules remain usable, but old check timestamps are not proof of freshness.
            if let legacyDefaults, legacyDefaults.integer(forKey: "specialScheduleParserVersion") == snapshot.parserVersion,
               let data = legacyDefaults.data(forKey: "cachedSpecialSchedules"), data.count <= Self.maximumBytes,
               let schedules = try? JSONDecoder().decode([PATCOSpecialSchedule].self, from: data) {
                for schedule in schedules {
                    snapshot.days[SpecialScheduleSnapshot.key(schedule.serviceDate)] = .init(schedule: schedule)
                }
            }
            return snapshot
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count <= Self.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        var snapshot = try JSONDecoder().decode(SpecialScheduleSnapshot.self, from: data)
        guard snapshot.schema == 1 else { throw CocoaError(.fileReadCorruptFile) }
        guard snapshot.days.values.allSatisfy({ day in
            day.failures >= 0
                && day.lastAttemptAt.map(SharedCacheValidation.date) != false
                && day.lastSuccessAt.map(SharedCacheValidation.date) != false
                && day.schedule.map { SharedCacheValidation.date($0.serviceDate) } != false
        }) else { throw CocoaError(.fileReadCorruptFile) }
        snapshot.days = snapshot.days.mapValues { day in
            var day = day
            day.failures = min(5, day.failures)
            return day
        }
        return snapshot.parserVersion == 5 ? snapshot : SpecialScheduleSnapshot()
    }

    private func transaction<T>(_ body: (inout SpecialScheduleSnapshot) throws -> T) throws -> T {
        try SharedRoutePersistence.withCoordinatedAccess(root: directory, lockName: "special-schedules.lock") {
            var snapshot = try read()
            let before = snapshot.days
            let result = try body(&snapshot)
            // Throttled checks share the dictionary storage and require no encoding.
            if before != snapshot.days || !FileManager.default.fileExists(atPath: file.path) {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let encoded = try encoder.encode(snapshot)
                guard encoded.count <= Self.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
                try encoded.write(to: file, options: .atomic)
            }
            return result
        }
    }

    struct Request: Codable, Sendable {
        let id: UUID
        let dates: [Date]
    }

    func begin(dates: [Date], now: Date, interval: TimeInterval, force: Bool,
               background: Bool = false) throws -> Request? {
        var replaced: [UUID: [Date]] = [:]
        let next: Request? = try transaction { snapshot in
            try snapshot.prune(at: now, protecting: dates)
            let due = dates.filter { date in
                if background, !force, let day = snapshot.days[SpecialScheduleSnapshot.key(date)],
                   day.requestID != nil, let start = day.lastAttemptAt,
                   (0..<SpecialScheduleSnapshot.checkWarningDelay).contains(now.timeIntervalSince(start)) {
                    return false
                }
                guard !force, let day = snapshot.days[SpecialScheduleSnapshot.key(date)],
                      let retry = day.retryDate(interval: interval == SpecialScheduleRefreshPolicy.widgetInterval
                        ? SpecialScheduleRefreshPolicy.widgetCheckInterval(for: date, now: now) : interval),
                      let attempted = day.lastAttemptAt,
                      attempted <= now else { return true }
                return now >= retry
            }
            guard !due.isEmpty else { return nil }
            let request = Request(id: UUID(), dates: due)
            for date in due {
                let key = SpecialScheduleSnapshot.key(date)
                var day = snapshot.days[key] ?? .init()
                if day.backgroundRequest == true, let id = day.requestID {
                    replaced[id, default: []].append(date)
                }
                day.backgroundRequest = background ? true : nil
                day.pendingPDF = nil
                day.requestID = request.id
                day.lastAttemptAt = now
                day.failed = true // Also covers a process dying before completion.
                snapshot.days[key] = day
            }
            return request
        }
        for (id, dates) in replaced {
            let reason = force ? "Forced refresh" : (background ? "Background retry" : "App check")
            WidgetRefreshHealth.recordActivity(.scheduleResult, reason: "\(reason) superseded pending transfer",
                                               transfer: id, dates: dates, superseded: dates)
        }
        return next
    }

    // Never advance verification on the listing or the PDF alone. The normal
    // completion transaction checks ownership again before publishing the pair.
    func pairPDF(_ step: SpecialScheduleSnapshot.PDFStep, link: SpecialScheduleLink,
                 requestID: UUID) throws -> SpecialScheduleBatch? {
        try transaction { snapshot in
            let key = SpecialScheduleSnapshot.key(link.date)
            guard var day = snapshot.days[key], day.backgroundRequest == true,
                  day.requestID == requestID, day.knownPDF == link else { return nil }
            guard let previous = day.pendingPDF else {
                day.pendingPDF = step
                snapshot.days[key] = day
                return nil
            }
            let received: SpecialScheduleSnapshot.PDFStep
            switch (previous, step) {
            case (.listed, _): received = step
            case (_, .listed): received = previous
            default: return nil
            }
            switch received {
            case .listed: return nil
            case .unchanged(let hash), .validated(let hash, _):
                guard let schedule = day.schedule, var check = day.lastCheck,
                      check.fingerprint == hash else { throw URLError(.cannotParseResponse) }
                if case .validated(_, let tag) = received { check.pdfETag = tag }
                check.detail = "Listing and unchanged PDF confirmed."
                return .init(schedules: [schedule], completedDates: [link.date], checks: [key: check])
            case .parsed(let schedule, let check):
                return .init(schedules: [schedule], completedDates: [link.date], checks: [key: check])
            case .failed(let check):
                return .init(failedDates: [link.date], checks: [key: check])
            }
        }
    }

    @discardableResult
    func complete(_ request: Request, batch: SpecialScheduleBatch,
                  now: Date, changesOnly: Bool = false) throws -> Bool {
        try completeReporting(request, batch: batch, now: now, changesOnly: changesOnly).reload
    }

    func completeReporting(_ request: Request, batch: SpecialScheduleBatch,
                           now: Date, changesOnly: Bool) throws -> (reload: Bool, accepted: [Date]) {
        try transaction { snapshot in
            let previous = changesOnly ? snapshot.revision : nil
            var warningChanged = false
            var accepted: [Date] = []
            for date in request.dates {
                let key = SpecialScheduleSnapshot.key(date)
                guard var day = snapshot.days[key], day.requestID == request.id else { continue }
                let priorWarning = snapshot.widgetStatus(for: date, at: now)
                accepted.append(date)
                let completed = batch.completedDates.contains { SpecialScheduleSnapshot.key($0) == key }
                if completed && !batch.failedDates.contains(where: { SpecialScheduleSnapshot.key($0) == key }) {
                    day.schedule = batch.schedules.first { SpecialScheduleSnapshot.key($0.serviceDate) == key }
                    day.lastSuccessAt = now
                    day.failed = false
                    day.failures = 0
                } else {
                    day.failed = true
                    day.failures = min(5, day.failures + 1)
                }
                var check = batch.checks[key] ?? SpecialScheduleCheck(
                    stage: day.failed ? "Check failed" : "Check completed",
                    detail: day.failed ? "The check did not complete; no further detail was recorded." : "Schedule check completed.")
                check.checkedAt = now
                check.retainedPreviousSchedule = day.failed && day.schedule != nil
                day.lastCheck = check
                day.requestID = nil
                day.backgroundRequest = nil
                day.pendingPDF = nil
                snapshot.days[key] = day
                if priorWarning != snapshot.widgetStatus(for: date, at: now) { warningChanged = true }
            }
            return (!accepted.isEmpty && (!changesOnly || warningChanged || previous != snapshot.revision), accepted)
        }
    }
}
