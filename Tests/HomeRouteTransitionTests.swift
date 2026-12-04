import Foundation
import XCTest
@testable import PATCOLogic

final class HomeRouteTransitionTests: XCTestCase {
    func testRouteEventsHaveExplicitPresentationEffects() {
        let events: [JourneyRouteEvent] = [.backgroundArrival, .estimatedArrival, .appArrival,
            .confirmedArrival, .reversal, .selection, .nearest, .recovery,
            .stationSelection, .stationRestored, .bootstrap, .unknown]
        for event in events {
            let route = SharedRouteCoordinator.Route(originId: "14", destinationId: "2",
                savedOriginId: "14", savedDestinationId: "2", revision: 42,
                updatedAt: Date(), reason: event.rawValue, manual: false)
            let transition = HomeRouteTransition(previousRevision: 41, route: route)
            XCTAssertTrue(transition.changed, event.rawValue)
            let arrivalEvents: [JourneyRouteEvent] = [.backgroundArrival, .estimatedArrival, .appArrival, .confirmedArrival]
            XCTAssertEqual(transition.completedStationId, arrivalEvents.contains(event) ? "14" : nil, event.rawValue)
            XCTAssertEqual(transition.clearsUndergroundEvidence,
                           event != .stationSelection && event != .stationRestored, event.rawValue)
            let duplicate = HomeRouteTransition(previousRevision: 42, route: route)
            XCTAssertFalse(duplicate.changed)
            XCTAssertNil(duplicate.completedStationId)
            XCTAssertFalse(duplicate.clearsUndergroundEvidence)
            XCTAssertEqual(HomeRouteTransition(previousRevision: nil, route: route), transition)
        }
    }
}
