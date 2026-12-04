import Foundation
import Combine

struct UpgradePolicy: Decodable {
    struct Rule: Decodable {
        let enforcementEnabled: Bool
        let minimumSupportedVersion: String
        let minimumSupportedBuild: Int
        let message: String

        func requiresUpdate(version: String, build: Int) -> Bool {
            enforcementEnabled && isBelowMinimum(version: version, build: build) == true
        }

        func isBelowMinimum(version: String, build: Int) -> Bool? {
            guard minimumSupportedBuild > 0, build > 0,
                  let current = Self.components(version),
                  let minimum = Self.components(minimumSupportedVersion) else { return nil }
            if current != minimum { return current.lexicographicallyPrecedes(minimum) }
            return build < minimumSupportedBuild
        }

        private static func components(_ version: String) -> [Int]? {
            let parts = version.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...3).contains(parts.count) else { return nil }
            var result: [Int] = []
            for part in parts {
                guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }),
                      let number = Int(part) else { return nil }
                result.append(number)
            }
            return result + Array(repeating: 0, count: 3 - result.count)
        }
    }
    let schemaVersion: Int
    let appStore: Rule
    let testFlight: Rule

    func rule(version: String, build: Int, isTestFlight: Bool) -> Rule? {
        guard schemaVersion == 2 else { return nil }
        let rule = isTestFlight ? testFlight : appStore
        return rule.requiresUpdate(version: version, build: build) ? rule : nil
    }
}

@MainActor
final class UpgradePolicyController: ObservableObject {
    static let policyURL = URL(string: "https://raw.githubusercontent.com/larryreeve/next_patco_train/main/upgrade-policy.json")!
    @Published private(set) var requiredUpdate: UpgradePolicy.Rule?
    @Published private(set) var configuredRule: UpgradePolicy.Rule?
    @Published private(set) var isChecking = false
    private let build: Int
    private let version: String
    let isTestFlight: Bool
    private let fetch: () async throws -> Data

    var wouldRequireUpdate: Bool? {
        configuredRule?.isBelowMinimum(version: version, build: build)
    }

    init(version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
         build: Int = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0,
         isTestFlight: Bool = Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt",
         fetch: @escaping () async throws -> Data = {
             #if DEBUG && targetEnvironment(simulator)
             if let fixture = ProcessInfo.processInfo.environment["PATCO_UI_UPGRADE_POLICY"] {
                 return Data(fixture.utf8)
             }
             #endif
             var request = URLRequest(url: UpgradePolicyController.policyURL,
                                      cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
             request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
             let (data, response) = try await URLSession.shared.data(for: request)
             guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                   data.count <= 65_536 else { throw URLError(.badServerResponse) }
             return data
         }) {
        self.build = build
        self.version = version
        self.isTestFlight = isTestFlight
        self.fetch = fetch
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let policy = try JSONDecoder().decode(UpgradePolicy.self, from: await fetch())
            configuredRule = policy.schemaVersion == 2 ? (isTestFlight ? policy.testFlight : policy.appStore) : nil
            requiredUpdate = policy.rule(version: version, build: build, isTestFlight: isTestFlight)
        } catch {
            // Never strand an offline rider behind a cached or unreadable policy.
            requiredUpdate = nil
            configuredRule = nil
        }
    }
}
