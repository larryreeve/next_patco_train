import Foundation

enum ArriveByPlanning {
    static func matching(_ departures: [Departure], deadline: Date, now: Date) -> [Departure] {
        departures.filter {
            !$0.isRemovedBySpecialSchedule && $0.departureDate >= now &&
            $0.arrivalDate <= deadline && $0.arrivalDate > $0.departureDate
        }.sorted {
            if $0.departureDate == $1.departureDate { return $0.arrivalDate < $1.arrivalDate }
            return $0.departureDate > $1.departureDate
        }
    }
}

enum DepartureTimePlanning {
    static func options(_ departures: [Departure], after earliest: Date, before end: Date,
                        returningFrom outbound: Departure? = nil) -> [Departure] {
        departures.filter { train in
            guard !train.isRemovedBySpecialSchedule, train.departureDate >= earliest,
                  train.departureDate < end, train.arrivalDate > train.departureDate else { return false }
            guard let outbound else { return true }
            return train.origin.id == outbound.destination.id && train.destination.id == outbound.origin.id
                && train.departureDate > outbound.arrivalDate
        }.sorted { $0.departureDate < $1.departureDate }
    }
}

struct DepartureReminderPlan: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case leave, departure }
    let kind: Kind
    let selectionKey: String
    let origin: String
    let destination: String
    let departure: Date
    let leaveBy: Date?
    var leadMinutes: Int? = nil
    var minutesBefore: Int { min(15, max(0, leadMinutes ?? 5)) }
    var timingText: String {
        minutesBefore == 0
            ? (kind == .leave ? "At leave-by time" : "At scheduled departure")
            : "\(minutesBefore) min before"
    }
    func withLeadMinutes(_ minutes: Int) -> Self {
        var copy = self
        copy.leadMinutes = min(15, max(0, minutes))
        return copy
    }
    var fireDate: Date { (kind == .leave ? leaveBy ?? departure : departure).addingTimeInterval(-Double(minutesBefore * 60)) }
    func canSchedule(at now: Date) -> Bool {
        fireDate.timeIntervalSince1970.isFinite && departure.timeIntervalSince1970.isFinite &&
        fireDate > now && departure > now && (kind != .leave || (leaveBy != nil && leaveBy! <= departure))
    }
    static func selectionKey(for departure: Departure) -> String {
        "\(departure.origin.id)|\(departure.destination.id)|\(departure.trip.id)|\(departure.departureDate.timeIntervalSince1970)"
    }
}

struct NightServiceWindow {
    let start: Date
    let end: Date
    let lookupEnd: Date
    let lateNightStart: Date
    let lateNightEnd: Date

    init(now: Date) {
        let calendar = PATCOClock.calendar
        let day = calendar.component(.hour, from: now) < 4
            ? calendar.date(byAdding: .day, value: -1, to: now)! : now
        start = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))!
        lateNightStart = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: day)!
        end = calendar.date(bySettingHour: 4, minute: 0, second: 0, of: tomorrow)!
        lateNightEnd = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: tomorrow)!
        lookupEnd = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: tomorrow)!
    }
}

struct NightServicePlan {
    let departures: [Departure]
    let lateNightDepartures: [Departure]
    let lastBeforeBreak: Departure?
    let resumesAt: Date?

    init(departures: [Departure], window: NightServiceWindow) {
        var seen = Set<Date>()
        let sorted = departures.filter {
            !$0.isRemovedBySpecialSchedule && $0.departureDate >= window.start
                && $0.departureDate < window.lookupEnd && seen.insert($0.departureDate).inserted
        }.sorted { $0.departureDate < $1.departureDate }
        self.departures = sorted.filter { $0.departureDate < window.end }
        lateNightDepartures = sorted.filter {
            $0.departureDate >= window.lateNightStart && $0.departureDate < window.lateNightEnd
        }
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

    func upcomingOvernightDepartures(at now: Date) -> [Departure] {
        let upcomingLate = lateNightDepartures.filter { $0.departureDate >= now }
        return upcomingLate.isEmpty ? departures.filter { $0.departureDate >= now } : upcomingLate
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
