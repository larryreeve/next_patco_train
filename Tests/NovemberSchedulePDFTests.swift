import Foundation
import PDFKit
import AppKit
import XCTest
@testable import PATCOLogic

final class NovemberSchedulePDFTests: XCTestCase {
    func testWeekdayPDFWithDirectionCaptionsStoredAfterTables() throws {
        let date = try XCTUnwrap(PATCOClock.calendar.date(from:
            DateComponents(year: 2026, month: 11, day: 30)))
        let file = URL(fileURLWithPath: "Tests/Fixtures/2026-11-30-weekday.pdf").absoluteURL
        let schedule = try PATCOSpecialScheduleLoader.parseSpecialSchedulePDF(
            data: Data(contentsOf: file), title: "Monday, November 30, 2026",
            serviceDate: date, sourceURL: file)
        let west = schedule.trips.filter { $0.directionId == 0 }
        let east = schedule.trips.filter { $0.directionId == 1 }
        XCTAssertEqual(west.count, 87)
        XCTAssertEqual(east.count, 84)
        XCTAssertEqual(west.first?.stopTimes[1], "04:32:00")
        XCTAssertEqual(west.first?.stopTimes[13], "04:58:00")
        XCTAssertEqual(east.first?.stopTimes[0], "04:30:00")
        XCTAssertEqual(east.first?.stopTimes[13], "04:58:00")
    }

    func testPositionReaderHandlesAllRealFixturesWithoutFallback() throws {
        for (name, west, east) in [("2026-12-01", 80, 78), ("2026-11-30-weekday", 87, 84), ("TW_2026-11-01", 60, 60)] {
            let url = URL(fileURLWithPath: "Tests/Fixtures/\(name).pdf")
            let document = try XCTUnwrap(PDFDocument(url: url))
            let trips = try XCTUnwrap(PATCOSpecialScheduleLoader.positionedScheduleTrips(from: document), name)
            XCTAssertEqual(trips.filter { $0.directionId == 0 }.count, west, name)
            XCTAssertEqual(trips.filter { $0.directionId == 1 }.count, east, name)
            try PATCOSpecialScheduleLoader.validatePDFTrips(trips)
        }
    }

    private func tablePDF(missingCell: Bool = false, duplicateCell: Bool = false,
                          reversedStations: Bool = false, skip: Bool = false) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 1200, height: 600)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        func draw(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat) {
            (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size)])
        }
        let names = ["LINDENWOLD", "ASHLAND", "WOODCREST", "HADDONFIELD", "WESTMONT", "COLLINGSWOOD",
                     "FERRY AVENUE", "BROADWAY", "CITY HALL", "FRANKLIN SQUARE", "8TH & MARKET",
                     "9/10TH & LOCUST", "12/13TH & LOCUST", "15/16TH & LOCUST"]
        // Deliberately store cells backwards and headings last, unlike visual reading order.
        for direction in (0...1).reversed() {
            let left: CGFloat = direction == 0 ? 20 : 620
            for row in (0...1).reversed() {
                for col in (0..<14).reversed() {
                    if missingCell && direction == 0 && row == 0 && col == 4 { continue }
                    let value = skip && col == 4 ? "\u{2014}" : String(format: "4:%02dA", row * 20 + col)
                    draw(value, x: left + CGFloat(col) * 39, y: 300 - CGFloat(row) * 20, size: 8)
                    if duplicateCell && direction == 0 && row == 0 && col == 4 {
                        draw("4:05A", x: left + CGFloat(col) * 39 + 3, y: 300, size: 8)
                    }
                }
            }
            var labels = direction == 0 ? names : Array(names.reversed())
            if reversedStations { labels.swapAt(3, 4) }
            for (col, label) in labels.enumerated() {
                context.saveGState()
                context.translateBy(x: left + CGFloat(col) * 39 + 18, y: 340)
                context.rotate(by: .pi / 2)
                draw(label, x: 0, y: 0, size: 8)
                context.restoreGState()
            }
            draw(direction == 0 ? "WESTBOUND TO PHILADELPHIA, PA" : "EASTBOUND TO LINDENWOLD, NJ",
                 x: left, y: 520, size: 14)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    func testPositionReaderIgnoresStorageOrderAndPreservesSkipColumns() throws {
        let data = try tablePDF(skip: true)
        let trips = try XCTUnwrap(PATCOSpecialScheduleLoader.positionedScheduleTrips(from: XCTUnwrap(PDFDocument(data: data))))
        XCTAssertEqual(trips.count, 4)
        XCTAssertEqual(trips[0].stopTimes[3], "04:03:00")
        XCTAssertEqual(trips[0].stopTimes[4], "")
        XCTAssertEqual(trips[0].stopTimes[5], "04:05:00")
    }

    func testRecognizedInvalidTablesCannotEscapeThroughFallback() throws {
        for data in [try tablePDF(missingCell: true), try tablePDF(duplicateCell: true), try tablePDF(reversedStations: true)] {
            XCTAssertThrowsError(try PATCOSpecialScheduleLoader.parseSpecialSchedulePDF(data: data,
                title: "Invalid", serviceDate: Date(), sourceURL: URL(string: "https://example.com/test.pdf")!)) { error in
                XCTAssertTrue(error.localizedDescription.contains("Schedule PDF"))
            }
        }
    }

    func testCommonValidationRejectsImplausibleJourneyAndAcceptsMidnight() throws {
        for times in [Array(repeating: "08:00:00", count: 14),
                      ["08:00:99"] + Array(repeating: "08:20:00", count: 13),
                      ["08:00:50", "08:00:10"] + Array(repeating: "08:20:00", count: 12)] {
            XCTAssertThrowsError(try PATCOSpecialScheduleLoader.validatePDFTrips([
                .init(directionId: 0, stopTimes: times), .init(directionId: 1, stopTimes: times)]))
        }
        let invalid = ["04:00:00"] + Array(repeating: "08:00:00", count: 13)
        XCTAssertThrowsError(try PATCOSpecialScheduleLoader.validatePDFTrips([
            .init(directionId: 0, stopTimes: invalid), .init(directionId: 1, stopTimes: invalid)]))
        let overnight = ["23:55:00"] + Array(repeating: "24:20:00", count: 13)
        XCTAssertNoThrow(try PATCOSpecialScheduleLoader.validatePDFTrips([
            .init(directionId: 0, stopTimes: overnight), .init(directionId: 1, stopTimes: overnight)]))
    }

    func testCheckedPDFRecordsFingerprintReaderAndExactFailureCell() throws {
        let link = SpecialScheduleLink(title: "Test", date: Date(), url: URL(string: "https://example.com/test.pdf")!)
        let valid = try tablePDF(skip: true)
        let first = try PATCOSpecialScheduleLoader.parseCheckedPDF(data: valid, link: link).1
        XCTAssertEqual(first.stage, "Parsed")
        XCTAssertEqual(first.reader, "Position-based reader v1")
        XCTAssertEqual(first.fingerprint?.count, 64)
        XCTAssertEqual(first.fingerprint, try PATCOSpecialScheduleLoader.parseCheckedPDF(data: valid, link: link).1.fingerprint)
        var changed = valid
        changed.append(Data("\n".utf8))
        XCTAssertNotEqual(first.fingerprint, try PATCOSpecialScheduleLoader.parseCheckedPDF(data: changed, link: link).1.fingerprint)
        XCTAssertThrowsError(try PATCOSpecialScheduleLoader.parseCheckedPDF(data: tablePDF(missingCell: true), link: link)) { error in
            guard let check = (error as? SpecialScheduleCheckFailure)?.check else { return XCTFail("Missing structured failure") }
            XCTAssertEqual(check.stage, "PDF parsing failed")
            XCTAssertEqual(check.reader, "Position-based reader v1")
            XCTAssertEqual(check.page, 1)
            XCTAssertEqual(check.direction, "Westbound")
            XCTAssertEqual(check.row, 1)
            XCTAssertEqual(check.station, "WESTMONT")
            XCTAssertTrue(check.text?.contains("4:03A") == true)
            XCTAssertEqual(check.fingerprint?.count, 64)
            XCTAssertEqual(check.sourceURL, link.url)
        }
    }

    func testBackwardClockRowsAreRejectedRatherThanMovedToTomorrow() throws {
        let backward = (["1:55A", "1:05A"] + Array(repeating: "1:10A", count: 12)).joined(separator: " ")
        XCTAssertNil(PATCOSpecialScheduleLoader.normalizedTripTimes(from: backward))
        let valid = Array(repeating: "3:00A", count: 14).joined(separator: " ")
        XCTAssertThrowsError(try PATCOSpecialScheduleLoader.scheduleTrips(from:
            "WESTBOUND\n\(backward)\nRETURN TO EASTERN STANDARD TIME (EST)\nEASTBOUND\n\(valid)"))
        let midnight = (["11:55P", "12:05A", "12:10A"] + Array(repeating: "12:15A", count: 11)).joined(separator: " ")
        let times = try XCTUnwrap(PATCOSpecialScheduleLoader.normalizedTripTimes(from: midnight))
        XCTAssertEqual(Array(times.prefix(3)), ["23:55:00", "24:05:00", "24:10:00"])
        let afterMidnightRollback = (["11:55P", "1:55A", "1:05A"] + Array(repeating: "1:10A", count: 11)).joined(separator: " ")
        XCTAssertNil(PATCOSpecialScheduleLoader.normalizedTripTimes(from: afterMidnightRollback))
    }

    func testCacheMigrationDiscardsUntouchedLegacyRecordsAndPrefersFreshPreviousDay() throws {
        let suite = "DST-cache-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let calendar = PATCOClock.calendar
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
        func schedule(_ title: String, date: Date, path: String) -> PATCOSpecialSchedule {
            .init(title: title, serviceDate: date, sourceURL: URL(string: "https://example.com/\(path).pdf")!,
                trips: [.init(directionId: 0, stopTimes: ["01:10:00"], clockOccurrence: .last)])
        }
        let old = schedule("Old", date: day, path: "nov1")
        let fresh = schedule("Fresh", date: day, path: "nov1")
        let untouched = schedule("Untouched", date: tomorrow, path: "nov2")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SpecialScheduleSnapshotStore(directory: root, legacyDefaults: defaults)
        func publish(_ schedules: [PATCOSpecialSchedule], dates: [Date]) throws {
            let request = try XCTUnwrap(store.begin(dates: dates, now: day, interval: 900, force: true))
            try store.complete(request, batch: .init(schedules: schedules, completedDates: dates), now: day)
        }
        defaults.set(try JSONEncoder().encode([old, untouched]), forKey: "cachedSpecialSchedules")
        defaults.set(4, forKey: "specialScheduleParserVersion")
        try publish([fresh], dates: [day])
        XCTAssertEqual(try store.read().schedules(for: [day, tomorrow]), [fresh], "Untouched legacy records must not be promoted")
        XCTAssertEqual(try store.read().parserVersion, 5)
        try publish([old, untouched], dates: [day, tomorrow])
        try publish([fresh], dates: [day])
        XCTAssertEqual(try store.read().schedules(for: [day]), [fresh], "Previous-day corrections must replace retained data")
        try publish([], dates: [day])
        XCTAssertEqual(try store.read().schedules(for: [day, tomorrow]), [untouched])
    }

    func testActualFallBackPDFKeepsBothRepeatedHoursAndDaytimeService() throws {
        let date = try XCTUnwrap(PATCOClock.calendar.date(from:
            DateComponents(year: 2026, month: 11, day: 1)))
        let file = URL(fileURLWithPath: "Tests/Fixtures/TW_2026-11-01.pdf").absoluteURL
        let schedule = try PATCOSpecialScheduleLoader.parseSpecialSchedulePDF(
            data: Data(contentsOf: file), title: "Sunday, November 1, 2026",
            serviceDate: date, sourceURL: file)
        let feed = try JSONDecoder().decode(PATCOFeed.self, from: Data(contentsOf:
            URL(fileURLWithPath: "NextPATCOTrain/Resources/patco_schedule.json")))
        let store = PATCOScheduleStore(feed: feed)
        store.applySpecialSchedules([schedule])
        XCTAssertFalse(schedule.hasUnconfirmedTimes)
        XCTAssertFalse(schedule.hasUnconfirmedTimes(on: date))
        XCTAssertEqual(try JSONDecoder().decode(PATCOSpecialSchedule.self,
            from: JSONEncoder().encode(schedule)), schedule)
        let ashland = try XCTUnwrap(store.stations.first { $0.name == "Ashland" })
        let locust = try XCTUnwrap(store.stations.first { $0.name == "15/16th and Locust" })
        for (origin, destination, direction) in [(ashland, locust, 0), (locust, ashland, 1)] {
            let parsed = schedule.trips.filter { $0.directionId == direction }
            let rejected = parsed.filter { trip in
                trip.stopTimes.contains { !$0.isEmpty && PATCOScheduleStore.scheduleDate(
                    serviceDate: date, timeString: $0, isSpecialSchedule: true,
                    clockOccurrence: trip.clockOccurrence) == nil }
            }
            let departures = store.departures(from: origin, to: destination, after: date, limit: nil)
                .filter { PATCOClock.calendar.isDate($0.departureDate, inSameDayAs: date) }
            print("PDF direction \(direction): parsed \(parsed.count), excluded \(rejected.count), departures \(departures.count)")
            XCTAssertEqual(parsed.count, 60)
            XCTAssertTrue(rejected.isEmpty)
            XCTAssertEqual(departures.count, 60)
            let repeated = departures.filter { PATCOClock.calendar.component(.hour, from: $0.departureDate) == 1 }
            XCTAssertEqual(repeated.count, 2)
            XCTAssertEqual(repeated.last!.departureDate.timeIntervalSince(repeated.first!.departureDate), 3600)
            let upcoming = store.departures(from: origin, to: destination,
                after: repeated.first!.departureDate.addingTimeInterval(1), limit: nil)
            XCTAssertEqual(upcoming.first?.departureDate, repeated.last?.departureDate)
            XCTAssertTrue(departures.allSatisfy(\.isSpecialSchedule))
            XCTAssertTrue(departures.contains { PATCOClock.calendar.component(.hour, from: $0.departureDate) == 8 })
            XCTAssertTrue(departures.contains { PATCOClock.calendar.component(.hour, from: $0.departureDate) == 22 })
        }
    }

    func testMarkerIsRequiredAndScopedToItsDirection() throws {
        let row = Array(repeating: "1:10A", count: 14).joined(separator: " ")
        let trips = try PATCOSpecialScheduleLoader.scheduleTrips(from:
            "WESTBOUND\n\(row)\nRETURN TO EASTERN STANDARD TIME (EST)\n\(row)\nEASTBOUND\n\(row)")
        XCTAssertEqual(trips.map(\.clockOccurrence), [.first, .last, nil])
        let legacy = Data(#"{"directionId":0,"stopTimes":["01:10:00"]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(PATCOSpecialSchedule.ScheduledTrip.self,
            from: legacy).clockOccurrence)
    }

    func testExplicitOccurrencesPreservePrintedClockTimes() throws {
        let iso = ISO8601DateFormatter()
        let day = try XCTUnwrap(iso.date(from: "2026-11-01T04:00:00Z"))
        func time(_ value: String, _ occurrence: PDFClockOccurrence) -> Date? {
            PATCOScheduleStore.scheduleDate(serviceDate: day, timeString: value,
                isSpecialSchedule: true, clockOccurrence: occurrence)
        }
        XCTAssertEqual(time("01:34:00", .first), iso.date(from: "2026-11-01T05:34:00Z"))
        XCTAssertEqual(time("01:34:00", .last), iso.date(from: "2026-11-01T06:34:00Z"))
        XCTAssertEqual(time("02:02:00", .first), iso.date(from: "2026-11-01T07:02:00Z"))
        XCTAssertEqual(time("24:01:00", .last), iso.date(from: "2026-11-02T05:01:00Z"))
        let spring = try XCTUnwrap(iso.date(from: "2026-03-08T05:00:00Z"))
        XCTAssertNil(PATCOScheduleStore.scheduleDate(serviceDate: spring, timeString: "02:10:00",
            isSpecialSchedule: true, clockOccurrence: .first))
    }
}
