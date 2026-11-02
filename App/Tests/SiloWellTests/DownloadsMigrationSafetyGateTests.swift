import Foundation
import XCTest
@testable import SiloWellApp

final class DownloadsMigrationSafetyGateTests: XCTestCase {
    func testExclusiveLeaseBlocksAnotherLeaseAndReleasesAfterThrow() throws {
        let root = try fixture()
        let lock = root.appendingPathComponent("operations.lock")
        enum Interruption: Error { case simulated }
        XCTAssertThrowsError(try { () throws -> Void in
            let lease = try DownloadsMigrationOperationLease(lockURL: lock)
            try withExtendedLifetime(lease) {
                XCTAssertThrowsError(try DownloadsMigrationOperationLease(lockURL: lock)) {
                    XCTAssertEqual($0 as? DownloadsMigrationOperationLease.Failure, .busy)
                }
                throw Interruption.simulated
            }
        }())
        let recovered = try DownloadsMigrationOperationLease(lockURL: lock)
        withExtendedLifetime(recovered) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: lock.path))
        }
    }

    func testProductionGateRejectsUnprovenLegacyEngineWithoutCallingMigration() throws {
        let root = try fixture()
        let instanceURL = root.appendingPathComponent("instance.lock")
        guard case .acquired(let instance) = SiloWellInstanceLease.acquire(lockFileURL: instanceURL) else {
            return XCTFail("Synthetic instance lock unavailable")
        }
        let lock = root.appendingPathComponent("operations.lock")
        let gate = ProductionDownloadsMigrationSafetyGate(instanceLease: instance, operationLockURL: lock)
        var called = false
        XCTAssertThrowsError(try gate.withQuiescentDownloads { called = true }) {
            XCTAssertEqual($0 as? ProductionDownloadsMigrationSafetyGate.Failure,
                           .legacyEngineQuiescenceUnproven)
        }
        XCTAssertFalse(called)
        XCTAssertFalse(SiloWellInstanceLease.acquire(lockFileURL: instanceURL).permitsLaunch)
        let released = try DownloadsMigrationOperationLease(lockURL: lock)
        withExtendedLifetime(released) {}
    }

    func testSymlinkAndHardlinkLocksAreRejected() throws {
        let root = try fixture()
        let target = root.appendingPathComponent("target")
        try Data("unchanged".utf8).write(to: target)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try DownloadsMigrationOperationLease(lockURL: link))
        let hardlink = root.appendingPathComponent("hardlink")
        try FileManager.default.linkItem(at: target, to: hardlink)
        XCTAssertThrowsError(try DownloadsMigrationOperationLease(lockURL: hardlink))
        XCTAssertEqual(try Data(contentsOf: target), Data("unchanged".utf8))
    }

    func testPythonSharedEngineLockCannotEnterWhileSwiftOwnsExclusiveLease() throws {
        let root = try fixture()
        let lock = root.appendingPathComponent(".silowell-downloads-engine-operations.lock")
        let script = """
        from pathlib import Path
        from operation_lock import engine_operation_lock, EngineOperationLockError
        try:
            with engine_operation_lock(Path(sys.argv[2]), timeout=0):
                sys.exit(42)
        except EngineOperationLockError:
            sys.exit(0)
        """
        do {
            let lease = try DownloadsMigrationOperationLease(lockURL: lock)
            try withExtendedLifetime(lease) {
                let process = try python(root: root, script: script)
                process.waitUntilExit()
                XCTAssertEqual(process.terminationStatus, 0)
            }
        }
        let afterRelease = try python(root: root, script: """
        from pathlib import Path
        from operation_lock import engine_operation_lock
        with engine_operation_lock(Path(sys.argv[2]), timeout=0):
            pass
        """)
        afterRelease.waitUntilExit()
        XCTAssertEqual(afterRelease.terminationStatus, 0)
    }

    func testPythonSharedLeaseBlocksProductionGateBeforeLegacyAdmission() throws {
        let root = try fixture()
        let ready = Pipe()
        let input = Pipe()
        let process = try python(root: root, script: """
        from pathlib import Path
        from operation_lock import engine_operation_lock
        with engine_operation_lock(Path(sys.argv[2]), timeout=0):
            print('R', end='', flush=True)
            sys.stdin.read(1)
        """, output: ready, input: input)
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        XCTAssertEqual(ready.fileHandleForReading.readData(ofLength: 1), Data("R".utf8))
        guard case .acquired(let instance) = SiloWellInstanceLease.acquire(
            lockFileURL: root.appendingPathComponent("instance.lock")) else {
            return XCTFail("Synthetic instance lock unavailable")
        }
        let gate = ProductionDownloadsMigrationSafetyGate(
            instanceLease: instance,
            operationLockURL: root.appendingPathComponent(".silowell-downloads-engine-operations.lock"))
        var called = false
        XCTAssertThrowsError(try gate.withQuiescentDownloads { called = true }) {
            XCTAssertEqual($0 as? DownloadsMigrationOperationLease.Failure, .busy)
        }
        XCTAssertFalse(called)
    }

    private func fixture() throws -> URL {
        try TestFixtureSupport.makeDirectory(for: self, prefix: "migration-safety-gate")
    }

    private func python(root: URL, script: String, output: Pipe? = nil, input: Pipe? = nil) throws -> Process {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: PythonRuntimeResolver.command)
        process.arguments = ["-B", "-c",
            "import sys, signal; signal.alarm(8); sys.path.insert(0, sys.argv[1])\n" + script,
            project.appendingPathComponent("Engine").path, root.appendingPathComponent("Data").path]
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["TMPDIR"] = root.path
        environment["SMART_DOWNLOADS_PROJECT_ROOT"] = project.path
        environment["SMART_DOWNLOADS_TEST_MODE"] = "1"
        environment["SMART_DOWNLOADS_SANDBOX_ROOT"] = project.appendingPathComponent("Tests/DownloadsSandbox").path
        process.environment = environment
        process.standardOutput = output ?? Pipe()
        process.standardInput = input ?? Pipe()
        try process.run()
        return process
    }
}
