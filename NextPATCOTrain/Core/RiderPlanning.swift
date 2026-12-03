import Foundation

struct NightServiceWindow {
    let start: Date
    let end: Date
    let lookupEnd: Date

    init(now: Date) {
        let calendar = PATCOClock.calendar
        let day = calendar.component(.hour, from: now) < 4
            ? calendar.date(byAdding: .day, value: -1, to: now)! : now
        start = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))!
        end = calendar.date(bySettingHour: 4, minute: 0, second: 0, of: tomorrow)!
        lookupEnd = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: tomorrow)!
    }
}

struct NightServicePlan {
    let departures: [Departure]
    let lastBeforeBreak: Departure?
    let resumesAt: Date?

    init(departures: [Departure], window: NightServiceWindow) {
        var seen = Set<Date>()
        let sorted = departures.filter {
            !$0.isRemovedBySpecialSchedule && $0.departureDate >= window.start
                && $0.departureDate < window.lookupEnd && seen.insert($0.departureDate).inserted
        }.sorted { $0.departureDate < $1.departureDate }
        self.departures = sorted.filter { $0.departureDate < window.end }
        // A long overnight gap is a timetable break, not a service-suspension claim.
        // Require a following departure so the end of a truncated feed cannot be a last train.
        let breaks = zip(sorted, sorted.dropFirst()).filter {
            $0.0.departureDate < window.end
                && $0.1.departureDate.timeIntervalSince($0.0.departureDate) >= 90 * 60
        }
        let longest = breaks.max {
            $0.1.departureDate.timeIntervalSince($0.0.departureDate)
                < $1.1.departureDate.timeIntervalSince($1.0.departureDate)
        }
        lastBeforeBreak = longest?.0
        resumesAt = longest?.1.departureDate
    }
}

struct RouteScheduleComparison {
    let added: [Date]
    let absent: [Date]
    let changedArrivalCount: Int

    init(regular: [Departure], special: [Departure], day: Date) {
        let calendar = PATCOClock.calendar
        func onDay(_ departures: [Departure]) -> [Departure] {
            departures.filter { !$0.isRemovedBySpecialSchedule && calendar.isDate($0.departureDate, inSameDayAs: day) }
        }
        let regular = onDay(regular)
        let special = onDay(special)
        let old = Set(regular.map(\.departureDate))
        let new = Set(special.map(\.departureDate))
        added = new.subtracting(old).sorted()
        absent = old.subtracting(new).sorted()
        changedArrivalCount = old.intersection(new).filter { time in
            Set(regular.filter { $0.departureDate == time }.map(\.arrivalDate))
                != Set(special.filter { $0.departureDate == time }.map(\.arrivalDate))
        }.count
    }

    var summary: String {
        if added.isEmpty && absent.isEmpty && changedArrivalCount == 0 {
            return "Departure and arrival times match the regular timetable for this route."
        }
        var parts: [String] = []
        if !added.isEmpty { parts.append("\(added.count) departure time\(added.count == 1 ? "" : "s") not in the regular timetable") }
        if !absent.isEmpty { parts.append("\(absent.count) regular departure time\(absent.count == 1 ? "" : "s") not listed") }
        if changedArrivalCount > 0 { parts.append("\(changedArrivalCount) arrival time\(changedArrivalCount == 1 ? "" : "s") changed") }
        return parts.joined(separator: "; ") + "."
    }
}

struct LastTrainReminderPlan: Codable, Equatable {
    let originID: String
    let destinationID: String
    let night: Date
    let departureDate: Date
    let travelMinutes: Int
    let bufferMinutes: Int

    var reminderDate: Date {
        departureDate.addingTimeInterval(-Double(travelMinutes + bufferMinutes) * 60)
    }

    func canSchedule(at now: Date) -> Bool {
        (0...120).contains(travelMinutes) && (5...60).contains(bufferMinutes)
            && reminderDate.timeIntervalSince(now) >= 1
    }
}

extension PATCOScheduleStore {
    func nightService(from origin: Station, to destination: Station, now: Date) -> NightServicePlan? {
        let window = NightServiceWindow(now: now)
        guard let endDate = scheduleFeedEndDate,
              PATCOClock.calendar.startOfDay(for: endDate) >= PATCOClock.calendar.startOfDay(for: window.lookupEnd),
              specialSchedule(on: window.start)?.hasUnconfirmedTimes != true,
              specialSchedule(on: window.end)?.hasUnconfirmedTimes != true else { return nil }
        return NightServicePlan(departures: departures(from: origin, to: destination, after: window.start, limit: nil), window: window)
    }

    func routeScheduleComparison(from origin: Station, to destination: Station, day: Date) -> RouteScheduleComparison? {
        guard let special = specialSchedule(on: day), !special.hasUnconfirmedTimes,
              let regular = standardScheduleDepartures(from: origin, to: destination, after: day) else { return nil }
        return RouteScheduleComparison(regular: regular,
            special: departures(from: origin, to: destination, after: PATCOClock.calendar.startOfDay(for: day), limit: nil), day: day)
    }
}
