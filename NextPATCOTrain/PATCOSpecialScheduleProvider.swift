import Observation
import Foundation
import PDFKit
import CryptoKit
#if canImport(WidgetKit)
import WidgetKit
#endif

@MainActor
@Observable
final class PATCOSpecialScheduleProvider {
    private(set) var specialSchedule: PATCOSpecialSchedule?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var lastUpdated: Date?
    private(set) var resultRevision = UUID()
    private var latestRequest = UUID()

    private let schedulesURL = URL(string: "https://www.ridepatco.org/schedules/schedules.asp")!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    func refresh(for date: Date = Date(), force: Bool = false) {
        Task {
            await refreshNow(for: date, force: force)
        }
    }

    func refreshNow(for date: Date = Date(), force: Bool = false) async {
        let request = UUID()
        latestRequest = request
        isLoading = true
        errorMessage = nil
        defer { if latestRequest == request { isLoading = false } }

        let result = await SharedSpecialScheduleCache.refreshIfNeeded(
            from: date,
            calendar: calendar,
            force: force,
            refreshInterval: SpecialScheduleRefreshPolicy.appInterval(for: date, calendar: calendar)
        )
        guard latestRequest == request, !Task.isCancelled else { return }
        specialSchedule = result.schedules.first {
            calendar.isDate($0.serviceDate, inSameDayAs: date)
        }
        lastUpdated = result.lastChecked
        resultRevision = UUID()
        if result.failed {
            errorMessage = "Unable to load PATCO special schedule"
        }
    }
}

struct PATCOSpecialScheduleLoader {
    static let schedulesURL = URL(string: "https://www.ridepatco.org/schedules/schedules.asp")!

    static func specialSchedule(for date: Date, calendar: Calendar) async throws -> PATCOSpecialSchedule? {
        try await specialSchedules(for: [date], calendar: calendar).first
    }

    static func specialSchedules(
        for dates: [Date],
        calendar: Calendar,
        optionalDates: [Date] = []
    ) async throws -> [PATCOSpecialSchedule] {
        let result = try await refreshSchedules(for: dates, calendar: calendar, optionalDates: optionalDates)
        guard result.failedDates.isEmpty else { throw URLError(.cannotLoadFromNetwork) }
        return result.schedules
    }

    typealias ScheduleBatch = SpecialScheduleBatch

    static func refreshSchedules(for dates: [Date], calendar: Calendar,
                                 optionalDates: [Date] = []) async throws -> ScheduleBatch {
        var request = URLRequest(url: schedulesURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 12
        let data: Data
        do {
            let (receivedData, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse, 200..<300 ~= httpResponse.statusCode else {
                let status = (response as? HTTPURLResponse).map { String($0.statusCode) } ?? "non-HTTP response"
                SharedWidgetDiagnostics.record("Special schedule check failed",
                    detail: "Listing HTTP response \(status); \(schedulesURL.absoluteString)")
                throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "Listing HTTP response \(status)"])
            }
            data = receivedData
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .badServerResponse {
                SharedWidgetDiagnostics.record("Special schedule check failed",
                    detail: "Listing download; \(schedulesURL.absoluteString); \(error)")
            }
            if error is CancellationError { throw error }
            throw SpecialScheduleCheckFailure(check: .init(stage: "Listing download failed",
                detail: error.localizedDescription, sourceURL: schedulesURL))
        }
        let links: [SpecialScheduleLink]
        do {
            links = try validatedScheduleLinks(from: String(decoding: data, as: UTF8.self),
                baseURL: schedulesURL, calendar: calendar)
        } catch {
            SharedWidgetDiagnostics.record("Special schedule check failed",
                detail: "Listing validation; \(schedulesURL.absoluteString); \(error)")
            throw SpecialScheduleCheckFailure(check: .init(stage: "Listing validation failed",
                detail: error.localizedDescription, sourceURL: schedulesURL))
        }
        return try await fetchScheduleChecks(links: links, dates: dates + optionalDates, calendar: calendar,
            fetch: checkedSpecialSchedule)
    }

    static func fetchSchedules(links: [SpecialScheduleLink], dates: [Date], calendar: Calendar,
                               fetch: (SpecialScheduleLink) async throws -> PATCOSpecialSchedule) async throws -> ScheduleBatch {
        try await fetchScheduleChecks(links: links, dates: dates, calendar: calendar) { link in
            (try await fetch(link), SpecialScheduleCheck(stage: "Parsed", detail: "Schedule parsed.", sourceURL: link.url))
        }
    }

    static func fetchScheduleChecks(links: [SpecialScheduleLink], dates: [Date], calendar: Calendar,
        fetch: (SpecialScheduleLink) async throws -> (PATCOSpecialSchedule, SpecialScheduleCheck)) async throws -> ScheduleBatch {
        var result = ScheduleBatch()
        for date in dates {
            try Task.checkCancellation()
            let key = SpecialScheduleSnapshot.key(date, calendar: calendar)
            guard let link = links.first(where: { calendar.isDate($0.date, inSameDayAs: date) }) else {
                result.completedDates.append(date)
                result.checks[key] = .init(stage: "No special schedule listed", detail: "The validated listing has no PDF for this date.", sourceURL: schedulesURL)
                continue
            }
            do {
                let (schedule, check) = try await fetch(link)
                result.schedules.append(schedule)
                result.checks[key] = check
                result.completedDates.append(date)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                SharedWidgetDiagnostics.record("Special schedule check failed",
                    detail: "PDF for \(SpecialScheduleSnapshot.key(date, calendar: calendar)); \(link.url.absoluteString); \(error); \(error.localizedDescription)")
                result.failedDates.append(date)
                result.checks[key] = (error as? SpecialScheduleCheckFailure)?.check ?? .init(
                    stage: "PDF check failed", detail: error.localizedDescription, sourceURL: link.url)
            }
        }
        return result
    }

    static func validatedScheduleLinks(from html: String, baseURL: URL, calendar: Calendar) throws -> [SpecialScheduleLink] {
        // Validate the actual schedule section, not navigation links or a generic
        // HTTP 200 error page. Every listed entry must have a recognized date.
        let pattern = #"<h2\b[^>]*>\s*(?:<b\b[^>]*>\s*)?Special\s+Schedule(?:\(s\)|s)?\s*</h2>\s*(?:</b>\s*)?<ul\b[^>]*>(.*?)</ul>"#
        let regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
        guard let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else { throw URLError(.cannotParseResponse) }
        let section = String(html[range])
        let links = specialScheduleLinks(from: section, baseURL: baseURL, calendar: calendar)
        let entries = try NSRegularExpression(pattern: #"<li\b"#, options: .caseInsensitive)
            .numberOfMatches(in: section, range: NSRange(section.startIndex..., in: section))
        guard links.count == entries,
              !links.isEmpty || section.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw URLError(.cannotParseResponse)
        }
        // LI end tags are optional on PATCO's page. Each entry needs one dated
        // timetable, but may also link to a news article explaining the change.
        let items = try NSRegularExpression(pattern: #"<li\b[^>]*>(.*?)(?=<li\b|$)"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators])
        let anchors = try NSRegularExpression(pattern: #"<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators])
        for item in items.matches(in: section, range: NSRange(section.startIndex..., in: section)) {
            guard let range = Range(item.range, in: section) else { throw URLError(.cannotParseResponse) }
            let html = String(section[range])
            let pdfCount = anchors.matches(in: html, range: NSRange(html.startIndex..., in: html)).filter { anchor in
                guard let href = Range(anchor.range(at: 1), in: html),
                      let url = URL(string: String(html[href]), relativeTo: baseURL) else { return false }
                return url.pathExtension.lowercased() == "pdf"
            }.count
            guard pdfCount == 1, specialScheduleLinks(from: html, baseURL: baseURL, calendar: calendar).count == 1 else {
                throw URLError(.cannotParseResponse)
            }
        }
        return links
    }

    static func specialScheduleLink(for date: Date, calendar: Calendar) async throws -> SpecialScheduleLink? {
        var request = URLRequest(url: schedulesURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 12

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, 200..<300 ~= httpResponse.statusCode else {
            throw URLError(.badServerResponse)
        }

        let html = String(decoding: data, as: UTF8.self)
        guard let link = try validatedScheduleLinks(from: html, baseURL: schedulesURL, calendar: calendar)
            .first(where: { calendar.isDate($0.date, inSameDayAs: date) }) else {
            return nil
        }

        return link
    }

    static func specialSchedule(from link: SpecialScheduleLink?) async throws -> PATCOSpecialSchedule? {
        guard let link else { return nil }
        return try await checkedSpecialSchedule(link).0
    }

    private static func checkedSpecialSchedule(_ link: SpecialScheduleLink) async throws -> (PATCOSpecialSchedule, SpecialScheduleCheck) {
        let pdfRequest = URLRequest(url: link.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        let pdfData: Data
        let tag: String?
        do {
            let (data, response) = try await URLSession.shared.data(for: pdfRequest)
            guard let httpResponse = response as? HTTPURLResponse, 200..<300 ~= httpResponse.statusCode else {
                let status = (response as? HTTPURLResponse).map { String($0.statusCode) } ?? "non-HTTP response"
                throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "PDF HTTP response \(status)"])
            }
            pdfData = data
            tag = SpecialScheduleCheck.strongETag(httpResponse.value(forHTTPHeaderField: "ETag"))
        } catch {
            if error is CancellationError { throw error }
            throw SpecialScheduleCheckFailure(check: .init(stage: "PDF download failed",
                detail: error.localizedDescription, sourceURL: link.url))
        }
        var result = try parseCheckedPDF(data: pdfData, link: link)
        result.1.pdfETag = tag
        return result
    }

    static func pdfFingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func parseCheckedPDF(data: Data, link: SpecialScheduleLink) throws -> (PATCOSpecialSchedule, SpecialScheduleCheck) {
        var check = SpecialScheduleCheck(stage: "PDF parsing", detail: "",
            sourceURL: link.url, fingerprint: pdfFingerprint(data))
        do {
            let schedule = try parseSpecialSchedulePDF(data: data, title: link.title,
                serviceDate: link.date, sourceURL: link.url, onReader: { check.reader = $0 })
            check.stage = "Parsed"
            check.detail = "\(schedule.trips.filter { $0.directionId == 0 }.count) westbound; \(schedule.trips.filter { $0.directionId == 1 }.count) eastbound trips."
            return (schedule, check)
        } catch {
            check.stage = "PDF parsing failed"
            check.detail = error.localizedDescription
            if let failure = error as? SchedulePDFError {
                check.page = failure.page
                check.direction = failure.direction
                check.row = failure.row
                check.station = failure.station
                check.text = failure.text
            }
            throw SpecialScheduleCheckFailure(check: check)
        }
    }

    static func specialScheduleLinks(from html: String, baseURL: URL, calendar: Calendar) -> [SpecialScheduleLink] {
        let pattern = #"<a\s+[^>]*href\s*=\s*["']([^"']+\.pdf)["'][^>]*>(.*?)</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }

        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            guard let hrefRange = Range(match.range(at: 1), in: html),
                  let titleRange = Range(match.range(at: 2), in: html) else {
                return nil
            }

            let title = String(html[titleRange])
                .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
                .htmlDecoded
                .trimmed
            guard let date = dateFromSpecialScheduleTitle(title, calendar: calendar),
                  let url = URL(string: String(html[hrefRange]), relativeTo: baseURL)?.absoluteURL else {
                return nil
            }

            return SpecialScheduleLink(title: title, date: date, url: url)
        }
    }

    private static func dateFromSpecialScheduleTitle(_ title: String, calendar: Calendar) -> Date? {
        let pattern = #"^[A-Za-z]+,\s+[A-Za-z]+\s+\d{1,2},\s+\d{4}"#
        guard let range = title.range(of: pattern, options: .regularExpression) else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE, MMMM d, yyyy"
        return formatter.date(from: String(title[range]))
    }

    static func parseSpecialSchedulePDF(data: Data, title: String, serviceDate: Date, sourceURL: URL,
                                       onReader: (String) -> Void = { _ in }) throws -> PATCOSpecialSchedule {
        onReader("PDF document decoding")
        guard let document = PDFDocument(data: data) else {
            throw SchedulePDFError(reason: "The downloaded file could not be decoded as a PDF")
        }

        let text = (0..<document.pageCount)
            .compactMap { document.page(at: $0).map(scheduleText(from:)) }
            .joined(separator: "\n")

        let trips: [PATCOSpecialSchedule.ScheduledTrip]
        onReader("Position-based reader v1")
        if let positioned = try positionedScheduleTrips(from: document) {
            trips = positioned
        } else if text.contains("MONDAY through FRIDAY"),
           text.contains("WESTBOUND TO PHILADELPHIA, PA EASTBOUND TO LINDENWOLD, NJ") {
            onReader("Legacy weekday reader")
            trips = try weekdayTimetableTrips(from: document)
        } else {
            onReader("Legacy text reader")
            trips = try scheduleTrips(from: text)
        }

        try validatePDFTrips(trips)
        return PATCOSpecialSchedule(title: title, serviceDate: serviceDate, sourceURL: sourceURL, trips: trips)
    }

    struct SchedulePDFError: LocalizedError {
        let reason: String
        var page: Int? = nil
        var direction: String? = nil
        var row: Int? = nil
        var station: String? = nil
        var text: String? = nil
        var errorDescription: String? {
            (["Schedule PDF: \(reason)"] + [page.map { "page \($0)" }, direction,
                row.map { "row \($0)" }, station, text].compactMap { $0 }).joined(separator: "; ")
        }
    }

    static func validatePDFTrips(_ trips: [PATCOSpecialSchedule.ScheduledTrip]) throws {
        guard Set(trips.map(\.directionId)) == Set([0, 1]) else {
            throw SchedulePDFError(reason: "Both directions are required")
        }
        var directionRows: [Int: Int] = [:]
        for trip in trips {
            directionRows[trip.directionId, default: 0] += 1
            let seconds = trip.stopTimes.filter { !$0.isEmpty }.compactMap { value -> Int? in
                let parts = value.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 3, (0...47).contains(parts[0]), (0...59).contains(parts[1]),
                      (0...59).contains(parts[2]) else { return nil }
                return parts[0] * 3600 + parts[1] * 60 + parts[2]
            }
            guard trip.stopTimes.count == 14, seconds.count >= 2,
                  seconds.count == trip.stopTimes.filter({ !$0.isEmpty }).count,
                  zip(seconds, seconds.dropFirst()).allSatisfy({ $0 <= $1 }),
                  let first = seconds.first, let last = seconds.last, last > first, last - first <= 120 * 60 else {
                throw SchedulePDFError(reason: "Incomplete row, invalid or backward time, zero-duration journey, or journey longer than two hours",
                    direction: trip.directionId == 0 ? "Westbound" : "Eastbound", row: directionRows[trip.directionId],
                    text: String(trip.stopTimes.joined(separator: " ").prefix(500)))
            }
        }
    }

    // PDF text storage order is not reading order. Resolve each cell using page coordinates.
    // nil means an unsupported layout; a recognized but invalid table must not fall back.
    static func positionedScheduleTrips(from document: PDFDocument) throws -> [PATCOSpecialSchedule.ScheduledTrip]? {
        var result: [PATCOSpecialSchedule.ScheduledTrip] = []
        let stations = ["LINDENWOLD", "ASHLAND", "WOODCREST", "HADDONFIELD", "WESTMONT",
                        "COLLINGSWOOD", "FERRY AVENUE", "BROADWAY", "CITY HALL", "FRANKLIN SQUARE",
                        "8TH & MARKET", "9/10TH & LOCUST", "12/13TH & LOCUST", "15/16TH & LOCUST"]
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex), let text = page.string else {
                throw SchedulePDFError(reason: "Page has no readable text", page: pageIndex + 1)
            }
            func matches(_ pattern: String) throws -> [(String, CGRect)] {
                let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
                return try regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
                    guard let range = Range(match.range, in: text), let selection = page.selection(for: match.range) else {
                        throw SchedulePDFError(reason: "Missing text coordinates", page: pageIndex + 1)
                    }
                    return (String(text[range]), selection.bounds(for: page))
                }
            }
            let west = try matches(#"WEST\s*BOUND TO PHILADELPHIA, PA"#)
            let east = try matches(#"EAST\s*BOUND TO LINDENWOLD, NJ"#)
            guard west.count == 1, east.count == 1,
                  west[0].1.maxX < east[0].1.minX,
                  abs(west[0].1.midY - east[0].1.midY) < max(west[0].1.height, east[0].1.height) else {
                return nil
            }
            var stationHeaders: [(String, CGRect)] = []
            for name in stations {
                let labels = try matches("(?<![A-Z0-9/])" + NSRegularExpression.escapedPattern(for: name) + "(?![A-Z])")
                    .filter { $0.1.maxY < min(west[0].1.minY, east[0].1.minY) }
                    .sorted { $0.1.maxY > $1.1.maxY }
                guard labels.count >= 2 else {
                    throw SchedulePDFError(reason: "Missing station header", page: pageIndex + 1, station: name)
                }
                stationHeaders.append(contentsOf: labels.prefix(2))
            }
            stationHeaders.sort { $0.1.midX < $1.1.midX }
            let divider = (stationHeaders[13].1.midX + stationHeaders[14].1.midX) / 2
            let tokens = try matches(#"\b\d{1,2}:\d{2}\s*[AP]\b|[\u00E0\u2014\u2192]"#)
            let markers = try matches("RETURN TO EASTERN STANDARD TIME")
            for direction in 0...1 {
                let heading = direction == 0 ? west[0].1 : east[0].1
                func inTable(_ rect: CGRect) -> Bool {
                    (direction == 0 ? rect.midX < divider : rect.midX >= divider) && rect.maxY < heading.minY
                }
                let names = direction == 0 ? stations : Array(stations.reversed())
                var columns: [CGRect] = []
                for name in names {
                    let labels = stationHeaders.filter { $0.0.uppercased() == name && inTable($0.1) }
                    guard let label = labels.max(by: { $0.1.maxY < $1.1.maxY }) else {
                        throw SchedulePDFError(reason: "Missing station header", page: pageIndex + 1,
                            direction: direction == 0 ? "Westbound" : "Eastbound", station: name)
                    }
                    columns.append(label.1)
                }
                guard zip(columns, columns.dropFirst()).allSatisfy({ $0.midX < $1.midX }) else {
                    throw SchedulePDFError(reason: "Station columns are out of order", page: pageIndex + 1,
                        direction: direction == 0 ? "Westbound" : "Eastbound")
                }
                let headerBottom = columns.map(\.minY).min()!
                let cells = tokens.filter { inTable($0.1) && $0.1.maxY < headerBottom }
                    .sorted { $0.1.midY > $1.1.midY }
                var rows: [[(String, CGRect)]] = []
                for cell in cells {
                    if let last = rows.last, let anchor = last.first,
                       abs(cell.1.midY - anchor.1.midY) <= min(cell.1.height, anchor.1.height) * 0.4 {
                        rows[rows.count - 1].append(cell)
                    } else { rows.append([cell]) }
                }
                var tableTrips: [PATCOSpecialSchedule.ScheduledTrip] = []
                let clockMarkers = markers.filter { inTable($0.1) }
                guard clockMarkers.count <= 1 else {
                    throw SchedulePDFError(reason: "Ambiguous clock-change markers", page: pageIndex + 1,
                        direction: direction == 0 ? "Westbound" : "Eastbound")
                }
                for (rowIndex, row) in rows.filter({ $0.contains(where: { $0.0.contains(":") }) }).enumerated() {
                    func rowFailure(_ reason: String, station: String? = nil) -> SchedulePDFError {
                        .init(reason: reason, page: pageIndex + 1, direction: direction == 0 ? "Westbound" : "Eastbound",
                              row: rowIndex + 1, station: station,
                              text: String(row.sorted { $0.1.midX < $1.1.midX }.map(\.0).joined(separator: " ").prefix(500)))
                    }
                    var values = Array<String?>(repeating: nil, count: 14)
                    for cell in row {
                        let index = columns.indices.min { abs(columns[$0].midX - cell.1.midX) < abs(columns[$1].midX - cell.1.midX) }!
                        let spacing = index == 13 ? columns[13].midX - columns[12].midX : columns[index + 1].midX - columns[index].midX
                        guard abs(columns[index].midX - cell.1.midX) < spacing * 0.5, values[index] == nil else {
                            throw rowFailure("Overlapping or misaligned cells", station: names[index])
                        }
                        values[index] = cell.0
                    }
                    if let missing = values.firstIndex(where: { $0 == nil }) {
                        throw rowFailure("Missing station cell", station: names[missing])
                    }
                    for (index, value) in values.enumerated() {
                        if let value, value.contains(":"), let token = scheduleTokens(in: value).first,
                           minutesAfterMidnight(from: token) == nil {
                            throw rowFailure("Invalid clock time", station: names[index])
                        }
                    }
                    guard let times = normalizedTripTimes(from: values.compactMap { $0 }.joined(separator: " ")) else {
                        throw rowFailure("Invalid or backward time")
                    }
                    let minutes = times.filter { !$0.isEmpty }.map { value -> Int in
                        let parts = value.split(separator: ":").compactMap { Int($0) }
                        return parts[0] * 60 + parts[1]
                    }
                    if let first = minutes.first, let last = minutes.last, last - first > 120 {
                        throw rowFailure("Journey longer than two hours")
                    }
                    let occurrence: PDFClockOccurrence? = clockMarkers.first.map { row[0].1.midY > $0.1.midY ? .first : .last }
                    tableTrips.append(.init(directionId: direction, stopTimes: times, clockOccurrence: occurrence))
                }
                guard !tableTrips.isEmpty else {
                    throw SchedulePDFError(reason: "Empty direction table", page: pageIndex + 1,
                        direction: direction == 0 ? "Westbound" : "Eastbound")
                }
                result.append(contentsOf: tableTrips)
            }
        }
        try validatePDFTrips(result)
        return result
    }

    static func scheduleText(from page: PDFPage) -> String {
        guard let text = page.string else { return "" }
        var lines: [(text: String, bounds: CGRect)] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byLines) { line, range, _, _ in
            guard let line, let selection = page.selection(for: NSRange(range, in: text)) else { return }
            lines.append((line, selection.bounds(for: page)))
        }
        func ordered(_ section: [(text: String, bounds: CGRect)]) -> String {
            section.sorted {
                if $0.bounds.midY.rounded() != $1.bounds.midY.rounded() { return $0.bounds.midY.rounded() > $1.bounds.midY.rounded() }
                return $0.bounds.minX < $1.bounds.minX
            }.map(\.text).joined(separator: "\n")
        }
        // Read side-by-side direction tables separately, then top-to-bottom within each table.
        let west = lines.first { $0.text.range(of: #"\bWEST\s*BOUND\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
        let east = lines.first { $0.text.range(of: #"\bEAST\s*BOUND\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
        if let west, let east,
           abs(west.bounds.midX - east.bounds.midX) > page.bounds(for: .mediaBox).width / 4 {
            let divider = (west.bounds.midX + east.bounds.midX) / 2
            return ordered(lines.filter { $0.bounds.midX < divider }) + "\n"
                + ordered(lines.filter { $0.bounds.midX >= divider })
        }
        return ordered(lines)
    }

    private static func weekdayTimetableTrips(from document: PDFDocument) throws -> [PATCOSpecialSchedule.ScheduledTrip] {
        guard document.pageCount == 1, let text = document.page(at: 0)?.string else {
            throw SchedulePDFError(reason: "Legacy weekday reader requires one readable page")
        }
        var trips: [PATCOSpecialSchedule.ScheduledTrip] = []
        var direction = 0
        var previousDeparture: Int?
        var inTable = false
        for line in text.components(separatedBy: .newlines) {
            if inTable && line.contains("MILES") { break }
            let tokens = scheduleTokens(in: line)
            if tokens.count != 14 {
                if inTable && tokens.count >= 2 {
                    throw SchedulePDFError(reason: "Incomplete weekday row", page: 1,
                        direction: direction == 0 ? "Westbound" : "Eastbound",
                        row: trips.filter { $0.directionId == direction }.count + 1, text: String(line.prefix(500)))
                }
                continue
            }
            guard let first = tokens.first, let departure = minutesAfterMidnight(from: first),
                  let times = normalizedTripTimes(from: line) else {
                throw SchedulePDFError(reason: "Invalid weekday row", page: 1,
                    direction: direction == 0 ? "Westbound" : "Eastbound",
                    row: trips.filter { $0.directionId == direction }.count + 1, text: String(line.prefix(500)))
            }
            inTable = true
            if let previousDeparture, departure < previousDeparture {
                guard direction == 0, previousDeparture >= 12 * 60, departure < 12 * 60 else {
                    throw SchedulePDFError(reason: "Ambiguous weekday direction boundary", page: 1, text: String(line.prefix(500)))
                }
                direction = 1
            }
            trips.append(.init(directionId: direction, stopTimes: times))
            previousDeparture = departure
        }
        guard trips.filter({ $0.directionId == 0 }).count >= 20,
              trips.filter({ $0.directionId == 1 }).count >= 20 else {
            throw SchedulePDFError(reason: "Legacy weekday reader found fewer than 20 trips in a direction", page: 1)
        }
        return trips
    }

    static func scheduleTrips(from text: String) throws -> [PATCOSpecialSchedule.ScheduledTrip] {
        var direction: Int?
        var trips: [PATCOSpecialSchedule.ScheduledTrip] = []
        var occurrences: [Int: PDFClockOccurrence] = [:]
        for line in text.components(separatedBy: .newlines) {
            let west = line.range(of: #"\bWEST\s*BOUND\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            let east = line.range(of: #"\bEAST\s*BOUND\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            guard !(west && east) else { throw SchedulePDFError(reason: "Both direction headings were extracted on one line", text: String(line.prefix(500))) }
            if west || east { direction = west ? 0 : 1 }
            if line.range(of: "RETURN TO EASTERN STANDARD TIME", options: .caseInsensitive) != nil {
                guard let direction else { throw SchedulePDFError(reason: "Clock-change marker has no direction", text: String(line.prefix(500))) }
                // Each direction table has its own marker. Earlier rows use the
                // first repeated hour; later rows use the second. Without a marker,
                // ambiguous clock times remain unresolved.
                for index in trips.indices where trips[index].directionId == direction
                    && trips[index].clockOccurrence == nil {
                    trips[index].clockOccurrence = .first
                }
                occurrences[direction] = .last
                continue
            }
            let tokens = scheduleTokens(in: line)
            // Continuation headers retain direction; incomplete timetable rows reject the entire PDF.
            guard tokens.count >= 2 else { continue }
            guard let direction, tokens.count == 14,
                  let times = normalizedTripTimes(from: tokens.joined(separator: " ")) else {
                throw SchedulePDFError(reason: "Missing direction, incomplete row, or invalid time",
                    direction: direction.map { $0 == 0 ? "Westbound" : "Eastbound" },
                    row: trips.filter { $0.directionId == direction }.count + 1, text: String(line.prefix(500)))
            }
            trips.append(.init(directionId: direction, stopTimes: times, clockOccurrence: occurrences[direction]))
        }
        guard trips.contains(where: { $0.directionId == 0 }),
              trips.contains(where: { $0.directionId == 1 }) else {
            throw SchedulePDFError(reason: "Text reader did not find both direction tables")
        }
        return trips
    }

    private static func scheduleTokens(in line: String) -> [String] {
        let pattern = "\\b\\d{1,2}:\\d{2}\\s*[AP]\\b|[\u{00E0}\u{2014}\u{2192}]"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }

        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        return regex.matches(in: line, range: range).compactMap { match in
            guard let tokenRange = Range(match.range, in: line) else {
                return nil
            }

            let token = String(line[tokenRange]).replacingOccurrences(of: " ", with: "")
            return ["\u{00E0}", "\u{2014}", "\u{2192}"].contains(token) ? token : token.uppercased()
        }
    }

    static func normalizedTripTimes(from row: String) -> [String]? {
        let tokens = scheduleTokens(in: row)
        guard tokens.count == 14 else { return nil }

        var previousMinutes: Int?
        var dayOffset = 0
        var normalizedTimes: [String] = []

        for token in tokens {
            if ["\u{00E0}", "\u{2014}", "\u{2192}"].contains(token) {
                normalizedTimes.append("")
                continue
            }
            guard let minutes = minutesAfterMidnight(from: token) else {
                return nil
            }

            if let previousMinutes, minutes < previousMinutes {
                // Only a PM-to-AM transition establishes midnight. A backward
                // clock within the repeated hour needs per-stop DST evidence.
                guard previousMinutes >= 12 * 60, minutes < 12 * 60, dayOffset == 0 else {
                    return nil
                }
                dayOffset = 24 * 60
            }

            previousMinutes = minutes
            normalizedTimes.append(String(format: "%02d:%02d:00", (minutes + dayOffset) / 60, minutes % 60))
        }

        return normalizedTimes
    }

    private static func minutesAfterMidnight(from token: String) -> Int? {
        let suffix = token.suffix(1)
        let time = token.dropLast()
        let pieces = time.split(separator: ":").compactMap { Int($0) }
        guard pieces.count == 2, (1...12).contains(pieces[0]), (0...59).contains(pieces[1]) else { return nil }

        var hour = pieces[0] % 12
        if suffix == "P" {
            hour += 12
        }

        return hour * 60 + pieces[1]
    }
}

struct SpecialScheduleLink: Codable, Sendable, Equatable {
    let title: String
    let date: Date
    let url: URL
}

typealias SpecialScheduleRefreshDeadline = RefreshDeadline<SharedSpecialScheduleCache.RefreshResult>

@MainActor
final class RefreshDeadline<Value: Sendable> {
    static func wait(until deadline: Date, operation: @escaping @Sendable () async -> Value) async -> Value? {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return nil }
        return await wait(nanoseconds: UInt64(remaining * 1_000_000_000), operation: operation)
    }

    private var continuation: CheckedContinuation<Value?, Never>?
    private var timeoutTask: Task<Void, Never>?

    static func wait(nanoseconds: UInt64 = 4_000_000_000,
                     operation: @escaping @Sendable () async -> Value) async -> Value? {
        let waiter = RefreshDeadline<Value>()
        return await withCheckedContinuation { continuation in
            waiter.continuation = continuation
            waiter.timeoutTask = Task {
                do { try await Task.sleep(nanoseconds: nanoseconds) }
                catch { return }
                waiter.finish(nil)
            }
            // The shared fetch may finish caching after this caller's deadline.
            Task { waiter.finish(await operation()) }
        }
    }

    private func finish(_ result: Value?) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation.resume(returning: result)
    }
}

actor SpecialScheduleRefreshCoordinator {
    private var pending: [String: Task<SharedSpecialScheduleCache.RefreshResult, Never>] = [:]

    func refresh(key: String, operation: @escaping @Sendable () async -> SharedSpecialScheduleCache.RefreshResult) async -> SharedSpecialScheduleCache.RefreshResult {
        if let task = pending[key] { return await task.value }
        let task = Task { await operation() }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        return result
    }
}

enum SharedSpecialScheduleCache {
    @MainActor static var appScheduleReload: ((String) -> Void)?
    private static let coordinator = SpecialScheduleRefreshCoordinator()

    struct RefreshResult {
        let schedules: [PATCOSpecialSchedule]
        let lastChecked: Date?
        let failed: Bool
        var selectedDateFailed: Bool = false
    }

    static func schedules(matching dates: [Date], calendar: Calendar) -> [PATCOSpecialSchedule] {
        snapshot().schedules(for: dates, calendar: calendar)
    }

    static var storage: SpecialScheduleSnapshotStore {
        .shared
    }

    static func snapshot() -> SpecialScheduleSnapshot {
        (try? storage.read()) ?? SpecialScheduleSnapshot()
    }

    static func refreshIfNeeded(
        from date: Date,
        calendar: Calendar,
        force: Bool = false,
        refreshInterval: TimeInterval = SpecialScheduleRefreshPolicy.widgetInterval
    ) async -> RefreshResult {
        await coordinator.refresh(key: dateKey(for: date, calendar: calendar) + ".\(force).\(refreshInterval)") {
            await performRefresh(from: date, calendar: calendar, force: force, refreshInterval: refreshInterval)
        }
    }

    private static func performRefresh(from date: Date, calendar: Calendar, force: Bool,
                                       refreshInterval: TimeInterval) async -> RefreshResult {
        await refresh(from: date, calendar: calendar, force: force, interval: refreshInterval,
            store: storage, now: Date.init, fetch: { dates in
                try await PATCOSpecialScheduleLoader.refreshSchedules(for: dates, calendar: calendar)
            }, published: {
                #if canImport(WidgetKit)
                Task { @MainActor in
                    let reason = "Schedule or verification status changed"
                    if let appScheduleReload { appScheduleReload(reason) }
                    else {
                        WidgetRefreshHealth.recordReload(reason)
                        InstalledWidgets.reload()
                    }
                }
                #endif
            })
    }

    static func refresh(from date: Date, calendar: Calendar, force: Bool, interval: TimeInterval,
                        store: SpecialScheduleSnapshotStore, now: () -> Date,
                        fetch: ([Date]) async throws -> PATCOSpecialScheduleLoader.ScheduleBatch,
                        published: () -> Void = {}) async -> RefreshResult {
        let dates = SpecialScheduleSnapshot.window(date, calendar: calendar)
        do {
            if let request = try await store.beginAsync(dates: dates, now: now(), interval: interval, force: force) {
                let batch: PATCOSpecialScheduleLoader.ScheduleBatch
                do {
                    batch = try await fetch(request.dates)
                    try Task.checkCancellation()
                } catch {
                    // Never convert cancellation or a failed check into verified regular service.
                    let check = (error as? SpecialScheduleCheckFailure)?.check ?? SpecialScheduleCheck(
                        stage: error is CancellationError ? "Check cancelled" : "Check failed", detail: error.localizedDescription)
                    let checks = Dictionary(uniqueKeysWithValues: request.dates.map { (SpecialScheduleSnapshot.key($0), check) })
                    if try await store.completeAsync(request, batch: .init(failedDates: request.dates, checks: checks), now: now(), changesOnly: true) {
                        published()
                    }
                    throw error
                }
                if try await store.completeAsync(request, batch: batch, now: now(), changesOnly: true) { published() }
            }
            let snapshot = try store.read()
            let days = dates.map { snapshot.days[SpecialScheduleSnapshot.key($0)] }
            let verifiedDates = days.compactMap { $0?.lastSuccessAt }
            return .init(schedules: snapshot.schedules(for: dates),
                lastChecked: verifiedDates.count == dates.count ? verifiedDates.min() : nil,
                failed: days.contains { $0?.failed != false },
                selectedDateFailed: snapshot.days[SpecialScheduleSnapshot.key(date)]?.failed != false)
        } catch {
            let cached = (try? store.read()) ?? SpecialScheduleSnapshot()
            return .init(schedules: cached.schedules(for: dates),
                lastChecked: cached.days[SpecialScheduleSnapshot.key(date)]?.lastSuccessAt,
                failed: true, selectedDateFailed: true)
        }
    }

    private static func dateKey(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

}

private extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    var htmlDecoded: String {
        var decoded = self
        let entities: [String: String] = [
            "&amp;": "&",
            "&quot;": "\"",
            "&#39;": "'",
            "&apos;": "'",
            "&lt;": "<",
            "&gt;": ">",
            "&nbsp;": " "
        ]

        for (entity, value) in entities {
            decoded = decoded.replacingOccurrences(of: entity, with: value)
        }

        return decoded
    }
}
