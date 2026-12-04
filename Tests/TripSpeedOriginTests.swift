import XCTest
import CoreLocation
@testable import PATCOLogic

final class TripSpeedOriginTests: XCTestCase {
    private let geometry = PATCOTrackGeometry(shapes: [[[39.95, -75.16], [39.97, -75.16]]])
    private let origin = CLLocation(latitude: 39.95, longitude: -75.16)
    private let destination = CLLocation(latitude: 39.97, longitude: -75.16)

    private func reading(_ latitude: Double, accuracy: Double = 5, speed: Double = 0) -> CLLocation {
        CLLocation(coordinate: .init(latitude: latitude, longitude: -75.16), altitude: 0,
            horizontalAccuracy: accuracy, verticalAccuracy: 1, course: 0, courseAccuracy: 1,
            speed: speed, speedAccuracy: 1, timestamp: Date())
    }

    func testOriginHidesStoppedAndMovingReadings() {
        for speed in [0.0, 5.0, 20.0] {
            XCTAssertFalse(TripSpeedPresentation.isBeyondOrigin(reading(39.95, speed: speed),
                origin: origin, destination: destination, geometry: geometry))
        }
    }

    func testNearOriginAndUncertainBoundaryRemainHidden() {
        XCTAssertFalse(TripSpeedPresentation.isBeyondOrigin(reading(39.951),
            origin: origin, destination: destination, geometry: geometry))
        XCTAssertFalse(TripSpeedPresentation.isBeyondOrigin(reading(39.9515, accuracy: 50),
            origin: origin, destination: destination, geometry: geometry))
    }

    func testLaterStopAndMovingTrainAreEligible() {
        for speed in [0.0, 20.0] {
            XCTAssertTrue(TripSpeedPresentation.isBeyondOrigin(reading(39.96, speed: speed),
                origin: origin, destination: destination, geometry: geometry))
        }
    }

    func testReverseDirectionUsesItsOwnOrigin() {
        XCTAssertFalse(TripSpeedPresentation.isBeyondOrigin(reading(39.97),
            origin: destination, destination: origin, geometry: geometry))
        XCTAssertTrue(TripSpeedPresentation.isBeyondOrigin(reading(39.96),
            origin: destination, destination: origin, geometry: geometry))
    }
}
