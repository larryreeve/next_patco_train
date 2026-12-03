import Foundation

struct SurveyDeviceSnapshot: Identifiable, Equatable {
    let id: String
    var name: String?
    var rssi: Int?
    var services: [String]
    let firstSeen: Date
    var lastSeen: Date

    init(id: String, fields: [String: String], at date: Date) {
        self.id = id
        self.services = []
        self.firstSeen = date
        self.lastSeen = date
        update(fields: fields, at: date)
    }

    mutating func update(fields: [String: String], at date: Date) {
        guard date >= lastSeen else { return }
        if let advertisedName = fields["advertisedName"], !advertisedName.isEmpty { name = advertisedName }
        rssi = fields["rssiDBm"].flatMap(Int.init).flatMap { $0 == 127 ? nil : $0 }
        if let advertisedServices = fields["serviceUUIDs"] {
            services = advertisedServices.split(separator: ",").map(String.init).sorted()
        }
        lastSeen = date
    }

    func isRecent(at date: Date) -> Bool {
        let age = date.timeIntervalSince(lastSeen)
        return age >= 0 && age <= 15
    }

    // Advertised names are hints, not authenticated hardware classifications.
    var isLikelyPhoneOrTablet: Bool {
        guard let name else { return false }
        let pattern = #"(?i)\b(iphone|ipad|smartphone|tablet|android\s+phone|galaxy\s+(tab\b|[sa]\d+\b|note\s*\d*\b|z\s+(fold|flip)\b)|pixel\s+\d+[a-z]*\b)"#
        return name.range(of: pattern, options: .regularExpression) != nil
    }

    var isLikelyAudioOrInputAccessory: Bool {
        guard let name else { return false }
        let pattern = #"(?i)(\b(earbuds?|headphones?|headset|speaker|keyboard|keybd|mouse|mice|airpods|earfun|tozo|beats|buds)\b|\bJBL[ _-]+(clip|flip|charge|go|xtreme|boombox|pulse|tune|live|wave|endurance|partybox)\b|\b(bose[ _-]+(qc|quietcomfort|soundlink)|momentum[ _-]+tw|m720[ _-]+triathlon)\b|(?:^|[ _-])(?:LE[ _-])?(?:WF|WH)[ _-](?:C|CH|XB|H|1000)[0-9A-Z-]*\b)"#
        return name.range(of: pattern, options: .regularExpression) != nil
    }

    func isExcluded(phonesAndTablets: Bool, accessories: Bool) -> Bool {
        (phonesAndTablets && isLikelyPhoneOrTablet) || (accessories && isLikelyAudioOrInputAccessory)
    }
}

struct SurveyNetworkSnapshot: Equatable {
    let fields: [String: String]
    let observedAt: Date

    var status: String {
        switch fields["pathStatus"] {
        case "available": "Available"
        case "unavailable": "Unavailable"
        case "requiresConnection": "Connection required"
        default: "Unknown"
        }
    }

    var interfaces: String {
        guard fields["pathStatus"] == "available" else { return "None in use" }
        let names = (fields["usesInterfaces"] ?? "").split(separator: ",").map {
            switch $0 {
            case "wifi": "Wi-Fi"
            case "cellular": "Cellular"
            case "ethernet": "Ethernet"
            case "loopback": "Loopback"
            default: "Other"
            }
        }
        return names.isEmpty ? "Not reported" : names.joined(separator: ", ")
    }

    var reason: String? {
        guard fields["pathStatus"] == "unavailable" else { return nil }
        switch fields["unsatisfiedReason"] {
        case "notAvailable": return "No available path"
        case "cellularDenied": return "Cellular access denied"
        case "wifiDenied": return "Wi-Fi access denied"
        case "localNetworkDenied": return "Local network access denied"
        case .some(let value): return value
        case nil: return "Not reported"
        }
    }
}
