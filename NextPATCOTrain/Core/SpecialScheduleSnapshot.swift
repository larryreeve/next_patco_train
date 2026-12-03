import Foundation
import CryptoKit

enum SpecialScheduleRefreshPolicy {
    static let widgetInterval: TimeInterval = 60 * 60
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
    static let maximumDays = 64
    struct Day: Codable {
        var schedule: PATCOSpecialSchedule?
        var requestID: UUID?
        var lastAttemptAt: Date?
        var lastSuccessAt: Date?
        var failed = true
        var failures = 0
        var lastCheck: SpecialScheduleCheck?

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
              let latest = calendar.date(byAdding: .day, value: 45, to: now) else {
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

    var verificationRevision: String { Self.digest(self) }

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
            days[Self.key(date)]?.retryDate(interval: SpecialScheduleRefreshPolicy.widgetInterval) ?? now
        }
        return max(now.addingTimeInterval(60), dates.min() ?? now)
    }

    static let widgetWarningAge: TimeInterval = 3 * 60 * 60
    // Allow the listing and up to three PDFs time to finish after the UI stops waiting.
    static let checkWarningDelay: TimeInterval = 90

    func widgetStatus(for date: Date, at now: Date) -> String? {
        // A retained, usable special schedule is not invalidated by an old check.
        if days[Self.key(date)]?.schedule != nil { return nil }
        if unappliedPDFURL(for: date) != nil { return "Special schedule not applied" }
        let relevant = [days[Self.key(date)]]
        let checked = relevant.compactMap { $0?.lastSuccessAt }.filter { $0 <= now }
        guard checked.count == relevant.count, let oldest = checked.min() else {
            return "A special schedule may apply"
        }
        return now.timeIntervalSince(oldest) >= Self.widgetWarningAge ? "A special schedule may apply" : nil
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
            return pending + [checked.addingTimeInterval(SpecialScheduleRefreshPolicy.widgetInterval),
                    checked.addingTimeInterval(Self.widgetWarningAge)]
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

    func completeAsync(_ request: Request, batch: SpecialScheduleBatch, now: Date) async throws -> Bool {
        try await Self.enqueueWrite { try complete(request, batch: batch, now: now) }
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
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let before = try encoder.encode(snapshot)
            let result = try body(&snapshot)
            let encoded = try encoder.encode(snapshot)
            guard encoded.count <= Self.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
            // Avoid publishing a new file for a throttled read-only check.
            if before != encoded || !FileManager.default.fileExists(atPath: file.path) {
                try encoded.write(to: file, options: .atomic)
            }
            return result
        }
    }

    struct Request: Sendable {
        let id: UUID
        let dates: [Date]
    }

    func begin(dates: [Date], now: Date, interval: TimeInterval, force: Bool) throws -> Request? {
        try transaction { snapshot in
            try snapshot.prune(at: now, protecting: dates)
            let due = dates.filter { date in
                guard !force, let day = snapshot.days[SpecialScheduleSnapshot.key(date)],
                      let retry = day.retryDate(interval: interval), let attempted = day.lastAttemptAt,
                      attempted <= now else { return true }
                return now >= retry
            }
            guard !due.isEmpty else { return nil }
            let request = Request(id: UUID(), dates: due)
            for date in due {
                let key = SpecialScheduleSnapshot.key(date)
                var day = snapshot.days[key] ?? .init()
                day.requestID = request.id
                day.lastAttemptAt = now
                day.failed = true // Also covers a process dying before completion.
                snapshot.days[key] = day
            }
            return request
        }
    }

    @discardableResult
    func complete(_ request: Request, batch: SpecialScheduleBatch,
                  now: Date) throws -> Bool {
        try transaction { snapshot in
            var accepted = false
            for date in request.dates {
                let key = SpecialScheduleSnapshot.key(date)
                guard var day = snapshot.days[key], day.requestID == request.id else { continue }
                accepted = true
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
                snapshot.days[key] = day
            }
            return accepted
        }
    }
}
