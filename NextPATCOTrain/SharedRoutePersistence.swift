import Foundation
import Darwin

/// Unlike a task group, returning at the deadline does not wait for a blocked child.
enum WidgetRefreshDeadline {
    private final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?
        private var tasks: [Task<Void, Never>] = []
        private var result: Bool?

        func install(_ continuation: CheckedContinuation<Bool, Never>) {
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }

        func retain(_ task: Task<Void, Never>) {
            lock.lock()
            if result != nil {
                lock.unlock()
                task.cancel()
            } else {
                tasks.append(task)
                lock.unlock()
            }
        }

        func finish(_ result: Bool) {
            lock.lock()
            guard self.result == nil else { lock.unlock(); return }
            self.result = result
            let continuation = self.continuation
            self.continuation = nil
            let tasks = self.tasks
            self.tasks = []
            lock.unlock()
            tasks.forEach { $0.cancel() }
            continuation?.resume(returning: result)
        }
    }

    static func run(seconds: TimeInterval = 20, operation: @escaping @Sendable () async -> Void) async -> Bool {
        let completion = Completion()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                completion.install(continuation)
                completion.retain(Task.detached(priority: .userInitiated) {
                    guard !Task.isCancelled else { return }
                    await operation()
                    completion.finish(true)
                })
                completion.retain(Task.detached {
                    do { try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) }
                    catch { return }
                    completion.finish(false)
                })
            }
        } onCancel: {
            completion.finish(false)
        }
    }
}

enum SharedStorageExecutor {
    private static let queue = DispatchQueue(label: "com.rhome.patconext.shared-storage", qos: .userInitiated)

    static func enqueue(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                dispatchPrecondition(condition: .notOnQueue(.main))
                continuation.resume(returning: work())
            }
        }
    }
}

/// Orders UI commands across suspension points without blocking the main thread.
@MainActor
final class MainActorSerialActions {
    private var tail: Task<Void, Never>?

    func run<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task {
            await previous?.value
            return await work()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    @discardableResult
    func submit(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = tail
        let task = Task {
            await previous?.value
            await work()
        }
        tail = task
        return task
    }
}

enum SharedRoutePersistence {
    enum Failure: String, Error {
        case storageUnavailable, lockFailed, readFailed, corruptData, backupFailed, writeFailed
    }

    static func report(_ failure: Failure) {
        let advice: String
        switch failure {
        case .storageUnavailable: advice = "Shared storage unavailable; unlock the device and retry. Route unchanged."
        case .lockFailed: advice = "Could not acquire the shared route lock. Retry the action."
        case .readFailed: advice = "Could not read the shared route. Existing files were preserved; retry after unlocking."
        case .corruptData: advice = "Shared route is unreadable and no valid backup is available. Files preserved for recovery."
        case .backupFailed: advice = "Could not preserve the previous route. Update cancelled; check available storage."
        case .writeFailed: advice = "Could not save the route. Retry the action and check available storage."
        }
        ArrivalDiagnostics.record("Route persistence: \(failure.rawValue)", detail: advice)
        SharedWidgetDiagnostics.record("Route persistence: \(failure.rawValue)", detail: advice)
    }

    /// Coordination grants background execution time before any file lock is acquired.
    /// Retain the nonblocking flock for compatibility with older extension processes.
    static func withCoordinatedAccess<T>(root: URL, lockName: String = "route.lock", operation: () throws -> T) throws -> T {
        do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        catch { throw Failure.storageUnavailable }
        let file = root.appendingPathComponent(lockName)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: file, options: [], error: &coordinationError) { url in
            result = Result {
                let descriptor = open(url.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
                guard descriptor >= 0 else { throw Failure.lockFailed }
                defer { close(descriptor) }
                guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw Failure.lockFailed }
                defer { flock(descriptor, LOCK_UN) }
                return try operation()
            }
        }
        guard coordinationError == nil, let result else { throw Failure.lockFailed }
        return try result.get()
    }

    /// Called only while holding route.lock. Missing data permits bootstrap; unreadable data does not.
    static func load(root: URL, onRecovery: (Int) -> Void = { _ in }) throws -> SharedRouteCoordinator.Route? {
        let file = root.appendingPathComponent("resolved-route.json")
        let backup = root.appendingPathComponent("resolved-route.backup.json")
        let data: Data?
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { data = nil }
        catch { throw Failure.readFailed }
        if let data, let route = try? JSONDecoder().decode(SharedRouteCoordinator.Route.self, from: data),
           valid(route) { return route }
        let backupData: Data?
        do { backupData = try Data(contentsOf: backup) }
        catch CocoaError.fileReadNoSuchFile { backupData = nil }
        catch { throw Failure.readFailed }
        guard let backupData,
              let restored = try? JSONDecoder().decode(SharedRouteCoordinator.Route.self, from: backupData), valid(restored) else {
            if data == nil && backupData == nil { return nil }
            throw Failure.corruptData
        }
        do {
            if let data {
                // Preserve damaged bytes before restoring; never quietly bootstrap over them.
                try data.write(to: root.appendingPathComponent("resolved-route.corrupt-\(UUID().uuidString).json"), options: .atomic)
            }
        } catch { throw Failure.backupFailed }
        do { try backupData.write(to: file, options: .atomic) }
        catch { throw Failure.writeFailed }
        onRecovery(restored.revision)
        return restored
    }

    static func save(_ route: SharedRouteCoordinator.Route, previous: SharedRouteCoordinator.Route?, root: URL,
                     beforeCommit: () throws -> Void = {}) throws {
        guard valid(route) else { throw Failure.writeFailed }
        if let previous {
            do {
                try JSONEncoder().encode(previous).write(to: root.appendingPathComponent("resolved-route.backup.json"), options: .atomic)
            } catch { throw Failure.backupFailed }
        }
        // A test seam for process death after backup but before the atomic commit.
        try beforeCommit()
        do {
            try JSONEncoder().encode(route).write(to: root.appendingPathComponent("resolved-route.json"), options: .atomic)
        } catch { throw Failure.writeFailed }
    }

    private static func valid(_ route: SharedRouteCoordinator.Route) -> Bool {
        (0...1_000_000_000).contains(route.revision)
            && SharedCacheValidation.date(route.updatedAt)
            && route.lastLocationAt.map(SharedCacheValidation.date) != false
            && route.journeySelectedAt.map(SharedCacheValidation.date) != false
    }
}
