#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import Foundation

struct WidgetActionProgressCheck {
    static func run() throws {
        if CommandLine.arguments.count == 2 {
            let root = URL(fileURLWithPath: CommandLine.arguments[1])
            print(WidgetActionProgress.begin(.refresh, directory: root) == nil ? "busy" : "started")
            return
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        precondition(WidgetActionProgress.current(now: now, directory: root) == nil)
        let first = WidgetActionProgress.begin(.reverse, now: now, directory: root)!
        precondition(WidgetActionProgress.current(now: now, directory: root) == first)
        precondition(WidgetActionProgress.begin(.mode, now: now, directory: root) == nil)
        precondition(first.isActive(at: now.addingTimeInterval(29)))
        precondition(!first.isActive(at: now.addingTimeInterval(30)))
        precondition(!first.isActive(at: now.addingTimeInterval(-1)))
        precondition(first.permitsWork(reserving: 8, at: now))
        precondition(first.permitsWork(reserving: 8, at: now.addingTimeInterval(15)))
        precondition(!first.permitsWork(reserving: 8, at: now.addingTimeInterval(16)))
        precondition(!first.permitsWork(at: now.addingTimeInterval(24)))
        precondition(!first.permitsWork(at: now.addingTimeInterval(-1)))
        precondition(WidgetActionProgress.current(now: now.addingTimeInterval(30), directory: root) == nil)
        let replacement = WidgetActionProgress.begin(.mode, now: now.addingTimeInterval(31), directory: root)!
        WidgetActionProgress.finish(first, directory: root)
        precondition(WidgetActionProgress.current(now: now.addingTimeInterval(31), directory: root) == replacement)
        WidgetActionProgress.finish(replacement, directory: root)
        precondition(WidgetActionProgress.current(now: now.addingTimeInterval(31), directory: root) == nil)

        let workers = try (0..<6).map { _ -> (Process, Pipe) in
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            process.arguments = [root.path]
            process.standardOutput = pipe
            try process.run()
            return (process, pipe)
        }
        let results = workers.map { process, pipe in
            process.waitUntilExit()
            precondition(process.terminationStatus == 0)
            return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!
        }
        precondition(results.filter { $0.contains("started") }.count == 1)
        let source = try SourceInspection.widget()
        let refresh = source.components(separatedBy: "private enum WidgetInteractiveRefresh {")[1]
            .components(separatedBy: "struct RefreshPATCOWidgetIntent")[0]
        precondition(!refresh.contains("for _ in"))
        precondition(refresh.contains("WidgetActionProgress.current()?.id == progress.id"))
        precondition(refresh.contains("canContinue(reserving: 8)"))
        precondition(source.contains("let guidanceAllowed = WidgetRefreshState.guidanceAllowed"))
        precondition(source.contains("timeline.guidanceAllowed != WidgetRefreshState.guidanceAllowed"))
        precondition(source.contains("let effectiveLocation = context.guidanceAllowed"))
        precondition(source.contains("let reachabilityMode = !context.guidanceAllowed ? nil"))
        precondition(source.contains("SharedReachabilityModeStore.savedMode(originId: $0.id, at: now)"))
        precondition(!source.contains("mode ?? .driving"))
        precondition(source.contains(".disabled(!WidgetReachabilitySettings.isEnabled)"))
        precondition(!source.contains(".disabled(!WidgetReachabilitySettings.isEnabled || self.mode == nil)"))
        precondition(source.contains("await WidgetActionProgress.beginRefresh()"))
        for kind in ["reverse", "mode"] {
            precondition(source.contains("WidgetActionProgress.begin(.\(kind))"))
        }
        let controls = source.components(separatedBy: "private struct WidgetRouteControls: View")[1]
            .components(separatedBy: "struct NextPATCOTrainHomeWidget")[0]
        for intent in ["ReversePATCOWidgetRouteIntent", "TogglePATCOReachabilityModeIntent"] {
            precondition(controls.contains("Toggle(isOn: false, intent: \(intent)("))
        }
        precondition(controls.contains("configuration.isPressed"))
        precondition(controls.components(separatedBy: "Toggle(isOn:").count == 4)
        precondition(controls.contains("Toggle(isOn: false, intent: RefreshPATCOWidgetIntent())"))
        precondition(!controls.contains("workingAction"))
        precondition(!controls.contains("@State"))
        precondition(source.components(separatedBy: "WidgetActionProgress.finish(progress)").count == 4)
        precondition(source.contains("[progress?.expiresAt, guidanceExpiration, feedback?.expiresAt]"))
        precondition(source.contains("$0.isActive(at: entryDate) ? $0.kind : nil"))
        precondition(controls.contains(".id(refreshDate)"))
        precondition(!controls.contains(".disabled(configuration.isOn)"))
        print("Widget action progress checks passed: completion, timeout, stale completion, clock rollback and six concurrent processes")
    }
}
