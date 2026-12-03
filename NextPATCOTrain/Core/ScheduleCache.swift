import Combine
import CoreLocation
import Foundation
import Darwin

enum PATCOFeedCache {
    private static let appGroup = "group.com.rhome.patconext"
    private static let scheduleDirectory = "Schedules"
    private static let feedFilename = "patco_schedule.json"
    private static let metadataFilename = "metadata.json"

    struct Snapshot: Codable {
        let feed: PATCOFeed
        let metadata: PATCOFeedMetadata
    }

    static func preferredSchedule(
        cached: (feed: PATCOFeed, metadata: PATCOFeedMetadata?)?,
        bundled: () throws -> PATCOFeed,
        now: Date
    ) throws -> (feed: PATCOFeed, metadata: PATCOFeedMetadata?) {
        // A still-valid download remains authoritative. An expired download must
        // not hide a usable schedule delivered by an app upgrade while offline.
        if let cached, !cached.feed.isExpired(on: now) { return cached }
        do {
            let feed = try bundled()
            try feed.validateStopIdentifiers()
            if let cached {
                let today = PATCOClock.formattedTime(now, format: "yyyyMMdd",
                    timeZone: PATCOClock.calendar.timeZone, locale: Locale(identifier: "en_US_POSIX"))
                guard !feed.isExpired(on: now), let start = feed.startDate, start <= today else { return cached }
            }
            return (feed, nil)
        } catch {
            if let cached { return cached }
            throw error
        }
    }

    static func loadCached(directory: URL = directoryURL) -> (feed: PATCOFeed, metadata: PATCOFeedMetadata?)? {
        if FileManager.default.fileExists(atPath: directory.appendingPathComponent("snapshot.json").path) {
            guard let snapshot = loadSnapshot(directory: directory) else { return nil }
            return (snapshot.feed, snapshot.metadata)
        }
        guard let feed = load(directory: directory) else { return nil }
        return (feed, loadMetadata(directory: directory))
    }

    static func load(directory: URL = directoryURL) -> PATCOFeed? {
        let snapshotURL = directory.appendingPathComponent("snapshot.json")
        if FileManager.default.fileExists(atPath: snapshotURL.path) {
            guard let snapshot = loadSnapshot(directory: directory),
                  (try? snapshot.feed.validateStopIdentifiers()) != nil else { return nil }
            return snapshot.feed
        }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(feedFilename)) else { return nil }
        return try? decodeValidatedFeed(data)
    }

    static func decodeValidatedFeed(_ data: Data) throws -> PATCOFeed {
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: data)
        try feed.validateStopIdentifiers()
        return feed
    }

    static func loadMetadata(directory: URL = directoryURL) -> PATCOFeedMetadata? {
        if FileManager.default.fileExists(atPath: directory.appendingPathComponent("snapshot.json").path) {
            return loadSnapshot(directory: directory)?.metadata
        }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(metadataFilename)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PATCOFeedMetadata.self, from: data)
    }

    static func loadSnapshot(directory: URL = directoryURL) -> Snapshot? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("snapshot.json")) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(Snapshot.self, from: data),
              (try? snapshot.feed.validateStopIdentifiers()) != nil else { return nil }
        return snapshot
    }

    static func save(_ feed: PATCOFeed, metadata: PATCOFeedMetadata, directory: URL = directoryURL,
                     write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) throws {
        try feed.validateStopIdentifiers()
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let metadataEncoder = JSONEncoder()
        metadataEncoder.dateEncodingStrategy = .iso8601
        let data = try metadataEncoder.encode(Snapshot(feed: feed, metadata: metadata))
        // One atomic replacement publishes data and provenance together. Legacy
        // files remain readable only until the first successful snapshot save.
        try write(data, directory.appendingPathComponent("snapshot.json"))
    }

    private static var directoryURL: URL {
        let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroup
        ) ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return container.appendingPathComponent(scheduleDirectory, isDirectory: true)
    }

}

extension PATCOFeed {
    var startDate: String? {
        (calendars.map(\.startDate) + addedServiceDates).min()
    }

    var endDate: String? {
        (calendars.map(\.endDate) + addedServiceDates).max()
    }

    private var addedServiceDates: [String] {
        let serviceIds = Set(trips.map(\.serviceId))
        return calendarDates.filter { $0.exceptionType == 1 && serviceIds.contains($0.serviceId) }.map(\.date)
    }

    var serviceEndDate: Date? {
        guard let endDate else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        formatter.dateFormat = "yyyyMMdd"
        return formatter.date(from: endDate)
    }

    func isExpired(on date: Date = Date()) -> Bool {
        guard let serviceEndDate,
              let expirationDate = PATCOClock.calendar.date(
                byAdding: .day,
                value: 1,
                to: serviceEndDate
              ) else {
            return true
        }
        return date >= expirationDate
    }
}
