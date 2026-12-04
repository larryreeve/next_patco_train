import Foundation
import CoreLocation

enum BluetoothReleaseAvailability {
    // Deferred beyond 1.4. Re-enabling also requires the Bluetooth usage description.
    static let isEnabled = false
}

enum BluetoothStationTestPolicy {
    static func shouldMonitor(foreground: Bool, session: JourneyProgressSession?, now: Date) -> Bool {
        foreground && session?.isActive(at: now) == true && hasCandidates(session: session)
    }

    static func canScan(foreground: Bool, session: JourneyProgressSession?, location: CLLocation? = nil, now: Date) -> Bool {
        shouldMonitor(foreground: foreground, session: session, now: now)
            && PhoneLocationPresentation.current(location, now: now) == nil
    }

    static func hasCandidates(session: JourneyProgressSession?) -> Bool {
        guard let session else { return false }
        let names = Set([session.originName, session.destinationName] + session.stops.map(\.name))
        return BluetoothStationEvidence.candidates.contains { names.contains($0.station) }
    }
}

// Kept separate from confirmed trip progress: a nearby radio is not proof of arrival.
struct BluetoothStationMarks: Codable, Equatable {
    let sessionKey: String
    private(set) var stations: [String: Date] = [:]

    mutating func record(_ reading: BluetoothStationEvidence.Reading, sessionKey: String, ambiguous: Bool) {
        guard self.sessionKey == sessionKey, reading.sustained, !ambiguous else { return }
        if stations[reading.candidate.station] == nil {
            stations[reading.candidate.station] = reading.lastSeen
        }
    }

    func stations(for sessionKey: String?) -> Set<String> {
        self.sessionKey == sessionKey ? Set(stations.keys) : []
    }
}

// Experimental identifiers from the two surveys on the tester's phone. Neither the
// shared service UUID nor the advertised name identifies a particular station.
struct BluetoothStationEvidence {
    struct Candidate: Equatable {
        let peripheralID: String
        let station: String
    }
    static let candidates: [Candidate] = [
        .init(peripheralID: "B483FC1D-1D5D-8B1C-099C-DF02333EE3D6", station: "Franklin Square"),
        .init(peripheralID: "72627BC4-AB81-5C7C-298A-FBE1569EE9B0", station: "8th and Market"),
        .init(peripheralID: "19D89091-48D2-ACC0-5B9B-B663F94817A5", station: "15/16th and Locust")
    ]
    struct Reading: Equatable {
        let candidate: Candidate
        let firstSeen: Date
        let lastSeen: Date
        let count: Int
        let rssi: Int
        var sustained: Bool { count >= 3 && lastSeen.timeIntervalSince(firstSeen) >= 4 }
    }
    private var readings: [String: Reading] = [:]

    mutating func observe(peripheralID: String, rssi: Int, at now: Date,
                          routeStations: Set<String>) -> Reading? {
        guard (-98 ... -1).contains(rssi),
              let candidate = Self.candidates.first(where: { $0.peripheralID == peripheralID }),
              routeStations.contains(candidate.station) else { return nil }
        let previous = readings[peripheralID]
        // Ignore duplicate/out-of-order callbacks; gaps break a continuous sighting.
        if let previous, now.timeIntervalSince(previous.lastSeen) < 2 { return nil }
        let continuous = previous.map { now.timeIntervalSince($0.lastSeen) <= 6 } ?? false
        let reading = Reading(candidate: candidate,
            firstSeen: continuous ? previous!.firstSeen : now,
            lastSeen: now, count: continuous ? previous!.count + 1 : 1, rssi: rssi)
        readings[peripheralID] = reading
        return reading
    }

    func current(at now: Date) -> [Reading] {
        readings.values.filter { (0 ... 10).contains(now.timeIntervalSince($0.lastSeen)) }
            .sorted { $0.candidate.station < $1.candidate.station }
    }
}
