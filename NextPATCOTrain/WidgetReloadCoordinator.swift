import Combine
import Foundation
import WidgetKit

/// Coalesces reload requests while ensuring the shared snapshot is committed first.
@MainActor
final class WidgetReloadCoordinator: ObservableObject {
    static let shared = WidgetReloadCoordinator()
    private static let urgentInterval: TimeInterval = 2
    private var lastSentAt: Date?
    private var pendingSend: Task<Void, Never>?
    private var reasons: [String] = []
    private var observedAt: Date?
    private var includeAllWidgets = false
    private var lastRequestAt: Date?
    private var pending: Task<Void, Never>?
    private(set) var pendingAt: Date?
    private let now: () -> Date
    private let sleep: (TimeInterval) async throws -> Void
    private let installed: () -> InstalledWidgets
    private let reload: () -> Void

    init(now: @escaping () -> Date = Date.init,
         sleep: @escaping (TimeInterval) async throws -> Void = {
             try await Task.sleep(for: .seconds($0))
         }, installed: @escaping () -> InstalledWidgets = { InstalledWidgets.current },
         reload: @escaping () -> Void = { InstalledWidgets.reload() }) {
        self.now = now
        self.sleep = sleep
        self.installed = installed
        self.reload = reload
    }

    func request(reason: String, force: Bool = false,
                 isActive: @escaping () -> Bool, publish: @escaping (Date) -> Void,
                 reloadAfterPublish: Bool = true) {
        guard !installed().isEmpty, isActive() || force else { return }
        let date = now()
        let interval: TimeInterval = force ? Self.urgentInterval : 60
        if let lastRequestAt, date >= lastRequestAt, date.timeIntervalSince(lastRequestAt) < interval {
            let deadline = lastRequestAt.addingTimeInterval(interval)
            if let pendingAt, pendingAt <= deadline { return }
            pending?.cancel()
            pendingAt = deadline
            pending = Task { [weak self] in
                guard let self else { return }
                do { try await sleep(deadline.timeIntervalSince(date) + 0.05) }
                catch { return }
                guard !Task.isCancelled else { return }
                pendingAt = nil
                pending = nil
                request(reason: reason, force: force, isActive: isActive, publish: publish, reloadAfterPublish: reloadAfterPublish)
            }
            SharedWidgetDiagnostics.record("App widget reload skipped", detail: "\(reason) throttled")
            return
        }
        pending?.cancel()
        pending = nil
        pendingAt = nil
        lastRequestAt = date
        publish(date)
        if reloadAfterPublish { sendReload(reason) }
    }

    // A schedule or recommendation can finish while a route is publishing.
    // Batch only committed changes, independently of pending snapshot work.
    func sendReload(_ reason: String, observed: Date? = nil, homeOnly: Bool = false,
                    batch: Bool = false) {
        guard homeOnly ? installed().contains(.home) : !installed().isEmpty else { return }
        if !reasons.contains(reason) { reasons.append(reason) }
        if let observed { observedAt = min(observedAt ?? observed, observed) }
        includeAllWidgets = includeAllWidgets || !homeOnly
        let elapsed = lastSentAt.map { now().timeIntervalSince($0) } ?? Self.urgentInterval
        let delay = max(batch ? 0.45 : 0, elapsed >= 0 ? Self.urgentInterval - elapsed : 0)
        if delay > 0 {
            guard pendingSend == nil else { return }
            pendingSend = Task { [weak self] in
                guard let self else { return }
                do { try await sleep(delay) }
                catch { return }
                guard !Task.isCancelled else { return }
                pendingSend = nil
                flushReload()
            }
            return
        }
        pendingSend?.cancel()
        pendingSend = nil
        flushReload()
    }

    func cancelPending() {
        pending?.cancel()
        pending = nil
        pendingAt = nil
        pendingSend?.cancel()
        pendingSend = nil
        reasons.removeAll()
        includeAllWidgets = false
        observedAt = nil
        lastRequestAt = nil
        lastSentAt = nil
    }

    func flushReload() {
        guard includeAllWidgets ? !installed().isEmpty : installed().contains(.home) else {
            cancelPending()
            return
        }
        pendingSend?.cancel()
        pendingSend = nil
        guard !reasons.isEmpty else { return }
        let reason = reasons.joined(separator: "; ")
        WidgetTimelinePolicy.markReload(scheduleOnly: reason == WidgetTimelinePolicy.scheduleReloadReason)
        let all = includeAllWidgets
        WidgetRefreshHealth.recordActivity(.reload, reason: reason, observed: observedAt)
        SharedWidgetDiagnostics.record("App requested widget reload", detail: reason)
        reasons.removeAll()
        observedAt = nil
        includeAllWidgets = false
        lastSentAt = now()
        if all { reload() }
        else { InstalledWidgets.reload(.home) }
    }

    func requestAsync(reason: String, force: Bool = false,
                      isActive: @escaping () -> Bool, publish: @escaping (Date) async -> Void) {
        request(reason: reason, force: force, isActive: isActive, publish: { [weak self] date in
            Task { [weak self] in
                guard let self, !self.installed().isEmpty else { return }
                await publish(date)
                self.sendReload(reason, batch: isActive())
            }
        }, reloadAfterPublish: false)
    }
}
