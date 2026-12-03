import XCTest
@testable import PATCOLogic

final class WirelessSurveySnapshotTests: XCTestCase {
    func testAudioAndInputAccessoryFilter() {
        for name in ["Bose QC Ultra Earbuds", "Dell Keybd ", "Dell Mouse", "EarFun Free 2S",
                     "JBL Clip 5", "JBL TUNE BUDS-LE", "LE-Beats Studio Pro #2", "LE_WF-C510",
                     "LE_WH-1000XM4", "M720 Triathlon", "MOMENTUM TW 4", "TOZO T6",
                     "WF-C510-GFP", "WH-CH720N", "AirPods Pro", "Bluetooth speaker", "Keyboard", "Galaxy Buds"] {
            var device = SurveyDeviceSnapshot(id: name, fields: ["advertisedName": name], at: Date())
            XCTAssertTrue(device.isLikelyAudioOrInputAccessory, name)
            XCTAssertTrue(device.isExcluded(phonesAndTablets: false, accessories: true), name)
            XCTAssertFalse(device.isExcluded(phonesAndTablets: false, accessories: false), name)
            device.update(fields: [:], at: Date().addingTimeInterval(2))
            XCTAssertTrue(device.isLikelyAudioOrInputAccessory, name)
        }
        for name in ["Platform Beacon", "Seos", "net", "Hume Band V2 AA13", "PLAUD_NOTE", "Apple", "Samsung", "Microphone"] {
            XCTAssertFalse(SurveyDeviceSnapshot(id: name, fields: ["advertisedName": name], at: Date()).isLikelyAudioOrInputAccessory, name)
        }
        XCTAssertFalse(SurveyDeviceSnapshot(id: "unknown", fields: [:], at: Date()).isLikelyAudioOrInputAccessory)
    }

    func testPhoneTabletNameFilterKeepsUnknownAndOtherEquipment() {
        for name in ["Larry's iPhone", "IPAD", "Galaxy S24", "Galaxy Tab S9", "Galaxy Z Fold 6",
                     "Pixel 9 Pro", "Android phone", "Station tablet"] {
            XCTAssertTrue(SurveyDeviceSnapshot(id: name, fields: ["advertisedName": name], at: Date()).isLikelyPhoneOrTablet, name)
        }
        for name in ["Apple", "Samsung", "Galaxy Buds", "Pixel Buds", "Galaxy Watch", "Platform Beacon", "Microphone", "Turntable"] {
            XCTAssertFalse(SurveyDeviceSnapshot(id: name, fields: ["advertisedName": name], at: Date()).isLikelyPhoneOrTablet, name)
        }
        XCTAssertFalse(SurveyDeviceSnapshot(id: "unknown", fields: [:], at: Date()).isLikelyPhoneOrTablet)
    }

    func testPhoneClassificationSurvivesNamelessAdvertisements() {
        let now = Date()
        var device = SurveyDeviceSnapshot(id: "phone", fields: ["advertisedName": "iPhone"], at: now)
        device.update(fields: [:], at: now.addingTimeInterval(2))
        XCTAssertTrue(device.isLikelyPhoneOrTablet)
    }
    func testDeviceFreshnessAndMetadata() {
        let now = Date(timeIntervalSince1970: 1000)
        var device = SurveyDeviceSnapshot(id: "device", fields: ["advertisedName": "Platform",
            "rssiDBm": "-61", "serviceUUIDs": "B,A"], at: now)
        XCTAssertEqual(device.name, "Platform")
        XCTAssertEqual(device.rssi, -61)
        XCTAssertEqual(device.services, ["A", "B"])
        XCTAssertTrue(device.isRecent(at: now.addingTimeInterval(15)))
        XCTAssertFalse(device.isRecent(at: now.addingTimeInterval(15.01)))
        XCTAssertFalse(device.isRecent(at: now.addingTimeInterval(-1)))
        device.update(fields: ["rssiDBm": "127"], at: now.addingTimeInterval(2))
        XCTAssertNil(device.rssi)
        XCTAssertEqual(device.name, "Platform")
        XCTAssertEqual(device.services, ["A", "B"])
        XCTAssertEqual(device.firstSeen, now)
        XCTAssertEqual(device.lastSeen, now.addingTimeInterval(2))
        device.update(fields: ["rssiDBm": "-1"], at: now)
        XCTAssertNil(device.rssi, "Out-of-order observations must not replace newer data")
    }

    func testUnnamedDeviceAndMissingStrength() {
        let device = SurveyDeviceSnapshot(id: "other", fields: [:], at: Date())
        XCTAssertNil(device.name)
        XCTAssertNil(device.rssi)
        XCTAssertTrue(device.services.isEmpty)
    }

    func testUnavailableCellularDoesNotClaimAnActiveInterface() {
        let snapshot = SurveyNetworkSnapshot(fields: ["pathStatus": "unavailable",
            "usesInterfaces": "ethernet", "unsatisfiedReason": "cellularDenied"], observedAt: Date())
        XCTAssertEqual(snapshot.status, "Unavailable")
        XCTAssertEqual(snapshot.interfaces, "None in use")
        XCTAssertEqual(snapshot.reason, "Cellular access denied")
    }

    func testNetworkInterfacesAndUnknownStates() {
        let snapshot = SurveyNetworkSnapshot(fields: ["pathStatus": "available",
            "usesInterfaces": "wifi,cellular", "unsatisfiedReason": "notAvailable"], observedAt: Date())
        XCTAssertEqual(snapshot.interfaces, "Wi-Fi, Cellular")
        XCTAssertNil(snapshot.reason)
        let unknown = SurveyNetworkSnapshot(fields: [:], observedAt: Date())
        XCTAssertEqual(unknown.status, "Unknown")
    }
}
