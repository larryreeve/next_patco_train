import XCTest
@testable import PATCOLogic

final class UpgradePolicyTests: XCTestCase {
    private func policy(enabled: Bool = true) -> Data {
        Data("""
        {"schemaVersion":2,
         "appStore":{"enforcementEnabled":\(enabled),"minimumSupportedVersion":"1.3","minimumSupportedBuild":20,"message":"Update"},
         "testFlight":{"enforcementEnabled":false,"minimumSupportedVersion":"1.4","minimumSupportedBuild":80,"message":"Beta"}}
        """.utf8)
    }

    func testVersionAndChannelRules() throws {
        let value = try JSONDecoder().decode(UpgradePolicy.self, from: policy())
        XCTAssertNotNil(value.rule(version: "1.3", build: 19, isTestFlight: false))
        XCTAssertNil(value.rule(version: "1.3.0", build: 20, isTestFlight: false))
        XCTAssertNil(value.rule(version: "1.3", build: 21, isTestFlight: false))
        XCTAssertNil(value.rule(version: "1.4", build: 1, isTestFlight: false))
        XCTAssertNil(value.rule(version: "1.10", build: 1, isTestFlight: false))
        XCTAssertNotNil(value.rule(version: "1.2", build: 99, isTestFlight: false))
        XCTAssertNil(value.rule(version: "1.3", build: 0, isTestFlight: false))
        XCTAssertNil(value.rule(version: "invalid", build: 1, isTestFlight: false))
        XCTAssertNil(value.rule(version: "1..3", build: 1, isTestFlight: false))
        XCTAssertNil(value.rule(version: "1.3", build: 19, isTestFlight: true))
        let disabled = try JSONDecoder().decode(UpgradePolicy.self, from: policy(enabled: false))
        XCTAssertNil(disabled.rule(version: "1.3", build: 19, isTestFlight: false))
        XCTAssertEqual(disabled.appStore.isBelowMinimum(version: "1.3", build: 19), true)
        XCTAssertEqual(disabled.appStore.isBelowMinimum(version: "1.3.0", build: 20), false)
        XCTAssertEqual(disabled.appStore.isBelowMinimum(version: "1.4", build: 1), false)
        XCTAssertEqual(disabled.appStore.isBelowMinimum(version: "1.2", build: 99), true)
        XCTAssertNil(disabled.appStore.isBelowMinimum(version: "invalid", build: 19))
    }

    @MainActor
    func testDisableAndOfflineReleaseExistingGate() async {
        var response = policy()
        var offline = false
        let controller = UpgradePolicyController(version: "1.3", build: 19, isTestFlight: false) {
            if offline { throw URLError(.notConnectedToInternet) }
            return response
        }
        await controller.check()
        XCTAssertNotNil(controller.requiredUpdate)
        XCTAssertEqual(controller.configuredRule?.minimumSupportedVersion, "1.3")
        response = policy(enabled: false)
        await controller.check()
        XCTAssertNil(controller.requiredUpdate)
        XCTAssertEqual(controller.configuredRule?.minimumSupportedBuild, 20)
        XCTAssertEqual(controller.configuredRule?.enforcementEnabled, false)
        XCTAssertEqual(controller.wouldRequireUpdate, true)
        response = policy()
        await controller.check()
        XCTAssertNotNil(controller.requiredUpdate)
        offline = true
        await controller.check()
        XCTAssertNil(controller.requiredUpdate)
        XCTAssertNil(controller.configuredRule)
        XCTAssertNil(controller.wouldRequireUpdate)
        XCTAssertFalse(controller.isChecking)
    }

    @MainActor
    func testMalformedPolicyFailsOpen() async {
        let controller = UpgradePolicyController(version: "1.3", build: 19, isTestFlight: false) { Data("invalid".utf8) }
        await controller.check()
        XCTAssertNil(controller.requiredUpdate)
    }
}
