#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import XCTest
import Foundation
import Darwin
import CoreLocation

struct RoutePersistenceCheck {
    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lockFile = root.appendingPathComponent("route.lock")
        func canAcquireLock() -> Bool {
            let descriptor = open(lockFile.path, O_CREAT | O_RDWR, 0o600)
            guard descriptor >= 0 else { return false }
            defer { close(descriptor) }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
            flock(descriptor, LOCK_UN)
            return true
        }
        let value = try SharedRoutePersistence.withCoordinatedAccess(root: root) {
            XCTAssertFalse(canAcquireLock(), "Cross-process exclusion must cover the entire transaction")
            return 42
        }
        XCTAssertEqual(value, 42)
        XCTAssertTrue(canAcquireLock(), "Successful operations must release the lock")
        expect(.writeFailed) {
            try SharedRoutePersistence.withCoordinatedAccess(root: root) {
                throw SharedRoutePersistence.Failure.writeFailed
            }
        }
        XCTAssertTrue(canAcquireLock(), "Failed operations must also release the lock")
        for name in ["route.lock", "widget-action.lock", "travel-estimate.lock"] {
            let descriptor = open(root.appendingPathComponent(name).path, O_CREAT | O_RDWR, 0o600)
            XCTAssertGreaterThanOrEqual(descriptor, 0)
            defer { close(descriptor) }
            try SharedRoutePersistence.withCoordinatedAccess(root: root, lockName: name) {
                XCTAssertNotEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
            }
            XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
            let started = Date()
            expect(.lockFailed) {
                try SharedRoutePersistence.withCoordinatedAccess(root: root, lockName: name) {
                    XCTFail("A contended legacy lock must not execute the operation")
                }
            }
            if name == "route.lock" {
                XCTAssertNil(SharedTripState.current(directory: root))
            } else if name == "widget-action.lock" {
                XCTAssertNil(WidgetActionProgress.begin(.refresh, directory: root))
            } else {
                XCTAssertFalse(SharedTravelTimeEstimateCache.clear(mode: .driving, directory: root))
            }
            XCTAssertLessThan(Date().timeIntervalSince(started), 2, "Contention must fail promptly")
            flock(descriptor, LOCK_UN)
        }
        let inaccessible = root.appendingPathComponent("not-a-directory")
        try Data().write(to: inaccessible)
        expect(.storageUnavailable) {
            try SharedRoutePersistence.withCoordinatedAccess(root: inaccessible) {
                XCTFail("Unavailable storage must not execute the mutation")
            }
        }
        require(try SharedRoutePersistence.load(root: root) == nil)
        let first = SharedRouteCoordinator.commit(originId: "A", destinationId: "B", directory: root)!
        let file = root.appendingPathComponent("resolved-route.json")
        let backup = root.appendingPathComponent("resolved-route.backup.json")
        let firstBytes = try Data(contentsOf: file)
        let second = SharedRouteCoordinator.reverse(expectedRevision: first.revision, directory: root)!
        XCTAssertTrue(second.revision == first.revision + 1)
        let savedBackup = try JSONDecoder().decode(SharedRouteCoordinator.Route.self, from: Data(contentsOf: backup))
        XCTAssertTrue(savedBackup == first)
        let corrupt = Data("broken json".utf8)
        try corrupt.write(to: file)
        let recovered = SharedRouteCoordinator.current(directory: root)!
        XCTAssertTrue(recovered == first)
        let damaged = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("resolved-route.corrupt-") }
        XCTAssertTrue(damaged.count == 1)
        require(try Data(contentsOf: damaged[0]) == corrupt)

        // Corruption without a backup must not be treated as first launch, even for manual route selection.
        try FileManager.default.removeItem(at: backup)
        try corrupt.write(to: file)
        XCTAssertTrue(SharedRouteCoordinator.commit(originId: "C", destinationId: "D", manual: true, directory: root) == nil)
        require(try Data(contentsOf: file) == corrupt)
        expect(.corruptData) { _ = try SharedRoutePersistence.load(root: root) }

        try firstBytes.write(to: file)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
        expect(.backupFailed) { try SharedRoutePersistence.save(second, previous: first, root: root) }
        let stations = [
            Station(id: "A", code: "2", name: "Origin", latitude: 40, longitude: -75, zone: "1", url: ""),
            Station(id: "B", code: "14", name: "Destination", latitude: 40.01, longitude: -75, zone: "6", url: "")
        ]
        let now = Date()
        let location = CLLocation(coordinate: stations[1].coordinate, altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 1, course: -1, speed: 0, timestamp: now)
        XCTAssertNil(SharedRouteCoordinator.checkArrival(expectedRevision: first.revision,
            location: location, stations: stations, now: now, directory: root),
            "Uncommitted arrival evidence must not escape a failed transaction")
        require(try Data(contentsOf: file) == firstBytes)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        expect(.readFailed) { _ = try SharedRoutePersistence.load(root: root) }
        expect(.writeFailed) { try SharedRoutePersistence.save(second, previous: nil, root: root) }
        print("Route persistence checks passed: missing, recovery, quarantine, corruption protection, read/backup/write failures")
    }

    static func require(_ condition: Bool, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(condition, file: file, line: line)
    }

    static func expect(_ failure: SharedRoutePersistence.Failure, operation: () throws -> Void) {
        do { try operation(); XCTFail("Expected \(failure)") }
        catch { XCTAssertTrue(error as? SharedRoutePersistence.Failure == failure, "Unexpected error: \(error)") }
    }
}
