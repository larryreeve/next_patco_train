import Combine
import CoreLocation
import Foundation
import Darwin

enum PATCOClock {
    // Formatters never escape this cache; all access and formatting hold its lock.
    private final class FormatterCache: @unchecked Sendable {
        let lock = NSLock()
        var formatters: [String: DateFormatter] = [:]
    }
    private static let formatterCache = FormatterCache()

    static func formattedTime(_ date: Date, format: String, timeZone: TimeZone,
                              locale: Locale = .current) -> String {
        formatterCache.lock.lock()
        defer { formatterCache.lock.unlock() }
        let key = "\(locale.identifier)|\(timeZone.identifier)|\(format)"
        let formatter: DateFormatter
        if let cached = formatterCache.formatters[key] {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            if formatterCache.formatters.count >= 16 { formatterCache.formatters.removeAll() }
            formatterCache.formatters[key] = formatter
        }
        return formatter.string(from: date)
    }
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    static func isRepeatedTime(_ date: Date) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let first = calendar.date(bySettingHour: parts.hour!, minute: parts.minute!, second: parts.second!,
                                  of: date, matchingPolicy: .strict, repeatedTimePolicy: .first)
        let last = calendar.date(bySettingHour: parts.hour!, minute: parts.minute!, second: parts.second!,
                                 of: date, matchingPolicy: .strict, repeatedTimePolicy: .last)
        return first != nil && last != nil && first != last
    }

    static func nextScheduleDay(after date: Date, lastAvailableDate: Date) -> Date? {
        guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)),
              next <= calendar.startOfDay(for: lastAvailableDate) else { return nil }
        return next
    }

    static func needsTimeZone(_ date: Date, relativeTo other: Date? = nil) -> Bool {
        isRepeatedTime(date) || other.map {
            calendar.timeZone.secondsFromGMT(for: date) != calendar.timeZone.secondsFromGMT(for: $0)
        } == true
    }

    static func timeZoneSuffix(_ date: Date, relativeTo other: Date? = nil) -> String {
        needsTimeZone(date, relativeTo: other) ? " \(calendar.timeZone.abbreviation(for: date) ?? "ET")" : ""
    }

    static func timeText(_ date: Date, locale: Locale = .current, relativeTo other: Date? = nil) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened,
            locale: locale, calendar: calendar, timeZone: calendar.timeZone))
            + timeZoneSuffix(date, relativeTo: other)
    }

    static func accessibleTimeText(_ date: Date, now: Date = Date(), relativeTo other: Date? = nil) -> String {
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = "Today"
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)),
                  calendar.isDate(date, inSameDayAs: tomorrow) {
            day = "Tomorrow"
        } else {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateStyle = .full
            formatter.timeStyle = .none
            day = formatter.string(from: date)
        }
        return "\(day), \(timeText(date, relativeTo: other))"
    }
}
