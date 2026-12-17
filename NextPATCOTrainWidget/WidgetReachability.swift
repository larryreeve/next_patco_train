import ActivityKit
import CoreLocation
import MapKit
import SwiftUI
import WidgetKit
import AppIntents

enum WidgetCatchStatus: Equatable {
    case reachable
    case tight
    case likelyMiss

    var color: Color {
        switch self {
        case .reachable:
            Color(red: 0.43, green: 0.86, blue: 0.55)
        case .tight:
            Color.patcoGold
        case .likelyMiss:
            Color(red: 1.0, green: 0.50, blue: 0.56)
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .reachable: "Likely to make this train"
        case .tight: "Timing is tight"
        case .likelyMiss: "Likely to miss this train"
        }
    }

    init(_ result: SharedTripState.CatchResult) {
        switch result.status {
        case .atStation, .comfortable: self = .reachable
        case .tight: self = .tight
        case .probablyMissed, .tooLate: self = .likelyMiss
        }
    }

    enum TravelMode {
        case walking
        case driving

        init(_ sharedMode: SharedReachabilityModeStore.Mode) {
            self = sharedMode == .driving ? .driving : .walking
        }

        var sharedMode: SharedReachabilityModeStore.Mode {
            self == .driving ? .driving : .walking
        }
    }

    static func reachabilityMode(
        for departure: Departure?,
        currentLocation: CLLocation?,
        now: Date
    ) -> TravelMode? {
        guard let departure, let currentLocation else { return nil }
        return SharedTripState.Guidance.resolve(origin: departure.origin, departureDate: departure.departureDate,
                                                location: currentLocation, now: now)?.mode.map(TravelMode.init)
    }
}
