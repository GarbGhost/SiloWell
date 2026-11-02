import Foundation
import XCTest
@testable import SiloWellApp

final class OfflineDownloadsCutoverTests: XCTestCase {
    func testPrepareAndCompletePreserveHistoryBackupAndAllowSafeRepeat() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-success")
        let setup = try makeSetup(in: fixture)
        let sortHistory = setup.roots.legacy.appendingPathComponent("sort_history.jsonl")
        let renameHistory = setup.roots.legacy.appendingPathComponent("rename_history.jsonl")
        let sortBytes = Data([
            "{\"id\":\"sort-1\",\"event\":\"applied\",\"timestamp\":\"2026-11-02T10:00:00Z\",\"old_name\":\"report.pdf\",\"new_name\":\"Report.pdf\"}",
            "{\"id\":\"clear-1\",\"event\":\"history_cleared\",\"timestamp\":\"2026-11-02T10:01:00Z\"}"
        ].joined(separator: "\n").appending("\n").utf8)
        let renameBytes = Data([
            "{\"id\":\"rename-1\",\"event\":\"independent_committed\",\"timestamp\":\"2026-11-02T10:02:00Z\"}",
            "{\"id\":\"rename-2\",\"event\":\"undone\",\"timestamp\":\"2026-11-02T10:03:00Z\"}"
        ].joined(separator: "\n").appending("\n").utf8)
        try FileManager.default.createDirectory(at: setup.roots.legacy, withIntermediateDirectories: true)
        try sortBytes.write(to: sortHistory)
        try renameBytes.write(to: renameHistory)
        try Data("unknown preserved bytes".utf8)
            .write(to: setup.roots.legacy.appendingPathComponent("future-format.bin"))

        let defaults = TestDefaultsStore()
        defaults.setValue(["restored-undo-id"], forKey: "tactra.sandbox.restoredFileIdentifiers")
        let migration = UserDefaultsMigration().migrate(from: defaults, to: TestDefaultsStore())
        XCTAssertTrue(migration.restoredFileIdentifiers.isTrusted)
        let destinationDefaults = TestDefaultsStore()
        let defaultsMigration = UserDefaultsMigration().migrate(from: defaults, to: destinationDefaults)
        XCTAssertTrue(defaultsMigration.restoredFileIdentifiers.isTrusted)
        let coordinator = setup.coordinator(
            boot: "boot-before",
            undoStateIsTrusted: { defaultsMigration.restoredFileIdentifiers.isTrusted }
        )

        try coordinator.prepare()
        XCTAssertTrue(FileManager.default.fileExists(atPath: setup.backup.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: setup.roots.silowell.path))
        try setup.coordinator(boot: "boot-after", undoStateIsTrusted: { true }).complete()

        XCTAssertEqual(try Data(contentsOf: setup.roots.silowell.appendingPathComponent("sort_history.jsonl")), sortBytes)
        XCTAssertEqual(try Data(contentsOf: setup.roots.silowell.appendingPathComponent("rename_history.jsonl")), renameBytes)
        XCTAssertEqual(try Data(contentsOf: setup.backup.appendingPathComponent("sort_history.jsonl")), sortBytes)
        XCTAssertEqual(try Data(contentsOf: setup.roots.legacy.appendingPathComponent("sort_history.jsonl")), sortBytes)
        XCTAssertEqual(
            destinationDefaults.object(forKey: "silowell.sandbox.restoredFileIdentifiers") as? [String],
            ["restored-undo-id"]
        )

        let laterEvents = Data([
            "{\"id\":\"sort-undo\",\"event\":\"undone\",\"timestamp\":\"2026-11-02T11:00:00Z\"}",
            "{\"id\":\"redo-1\",\"event\":\"independent_committed\",\"timestamp\":\"2026-11-02T11:01:00Z\"}"
        ].joined(separator: "\n").appending("\n").utf8)
        let handle = try FileHandle(forWritingTo: setup.roots.silowell.appendingPathComponent("sort_history.jsonl"))
        try handle.seekToEnd()
        try handle.write(contentsOf: laterEvents)
        try handle.close()

        try setup.coordinator(boot: "boot-after", undoStateIsTrusted: { true }).complete()
        let finalHistory = try Data(contentsOf: setup.roots.silowell.appendingPathComponent("sort_history.jsonl"))
        var expectedHistory = sortBytes
        expectedHistory.append(laterEvents)
        XCTAssertEqual(finalHistory, expectedHistory)
        XCTAssertEqual(try Data(contentsOf: setup.roots.legacy.appendingPathComponent("sort_history.jsonl")), sortBytes)
        XCTAssertEqual(
            DownloadsStorageBootstrap(instanceLease: setup.lease, operationLockURL: setup.operationLock)
                .resolve(legacyRoot: setup.roots.legacy, silowellRoot: setup.roots.silowell,
                         intent: .ordinaryLaunch, safetyGate: ProductionDownloadsMigrationSafetyGate(instanceLease: setup.lease, operationLockURL: setup.operationLock)),
            .selected(setup.roots.silowell)
        )
        let lateHandle = try FileHandle(forWritingTo: setup.roots.legacy.appendingPathComponent("sort_history.jsonl"))
        try lateHandle.seekToEnd()
        try lateHandle.write(contentsOf: Data("{\"id\":\"late-legacy\",\"event\":\"history_cleared\",\"timestamp\":\"2026-11-02T12:00:00Z\"}\n".utf8))
        try lateHandle.close()
        XCTAssertThrowsError(try setup.coordinator(boot: "boot-after", undoStateIsTrusted: { true }).complete()) {
            XCTAssertEqual($0 as? OfflineDownloadsCutoverCoordinator.Failure, .sourceChangedSincePreparation)
        }
        XCTAssertEqual(try Data(contentsOf: setup.roots.silowell.appendingPathComponent("sort_history.jsonl")), expectedHistory)
    }

    func testPreparationIsRequiredConfirmationIsRequiredAndCurrentBootCannotComplete() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-prerequisites")
        let setup = try makeSetup(in: fixture)
        try seedLegacy(in: setup.roots.legacy)

        XCTAssertThrowsError(try setup.coordinator(boot: "boot-1", confirmed: false).prepare())
        XCTAssertFalse(FileManager.default.fileExists(atPath: setup.backup.path))
        XCTAssertThrowsError(try setup.coordinator(boot: "boot-1").complete()) {
            XCTAssertEqual($0 as? OfflineDownloadsCutoverCoordinator.Failure, .preparationRecordMissing)
        }
        try setup.coordinator(boot: "boot-1").prepare()
        XCTAssertThrowsError(try setup.coordinator(boot: "boot-1").complete()) {
            XCTAssertEqual($0 as? OfflineDownloadsCutoverGate.Failure, .rebootRequired)
        }
        try Data("invalid preparation record".utf8).write(to: setup.record, options: .atomic)
        XCTAssertThrowsError(try setup.coordinator(boot: "boot-2").complete()) {
            XCTAssertEqual($0 as? OfflineDownloadsCutoverCoordinator.Failure, .preparationRecordInvalid)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: setup.roots.silowell.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: setup.roots.legacy.path))
    }

    func testBusyEngineLockAndKnownRestartSourcesRefusePreparation() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-lock")
        let setup = try makeSetup(in: fixture)
        try seedLegacy(in: setup.roots.legacy)
        var heldLock: DownloadsMigrationOperationLease? = try DownloadsMigrationOperationLease(lockURL: setup.operationLock)
        XCTAssertThrowsError(try setup.coordinator(boot: "boot-1").prepare()) {
            XCTAssertEqual($0 as? DownloadsMigrationOperationLease.Failure, .busy)
        }
        withExtendedLifetime(heldLock) {}
        heldLock = nil

        let launchAgent = setup.launchAgents.appendingPathComponent("com.example.old.plist")
        let plist: [String: Any] = [
            "Label": "com.example.old",
            "ProgramArguments": ["/Applications/Tactra.app/Contents/MacOS/Tactra"]
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: launchAgent)
        XCTAssertThrowsError(try setup.coordinator(boot: "boot-1").prepare()) {
            XCTAssertEqual(String(reflecting: $0), String(reflecting: OfflineDownloadsCutoverGate.Failure.knownRestartSource(launchAgent.path)))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: setup.backup.path))

        let loginItemSetup = try makeSetup(
            in: TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-login-item")
        )
        try seedLegacy(in: loginItemSetup.roots.legacy)
        XCTAssertThrowsError(try loginItemSetup.coordinator(boot: "boot-1", loginItemIsEnabled: true).prepare()) {
            XCTAssertEqual($0 as? OfflineDownloadsCutoverGate.Failure, .knownRestartSource("SMAppService.mainApp"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: loginItemSetup.backup.path))
    }

    func testChangedSourceAndConflictingDestinationFailWithoutOverwritingEitherStore() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-conflicts")
        let setup = try makeSetup(in: fixture)
        try seedLegacy(in: setup.roots.legacy)
        try setup.coordinator(boot: "boot-1").prepare()
        let sourceJournal = setup.roots.legacy.appendingPathComponent("sort_history.jsonl")
        let changed = Data("{\"id\":\"late\",\"event\":\"history_cleared\",\"timestamp\":\"2026-11-02T12:00:00Z\"}\n".utf8)
        let sourceHandle = try FileHandle(forWritingTo: sourceJournal)
        try sourceHandle.seekToEnd()
        try sourceHandle.write(contentsOf: changed)
        try sourceHandle.close()
        XCTAssertThrowsError(try setup.coordinator(boot: "boot-2").complete()) {
            XCTAssertEqual($0 as? OfflineDownloadsCutoverCoordinator.Failure, .sourceChangedSincePreparation)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: setup.roots.silowell.path))
        XCTAssertEqual(try Data(contentsOf: sourceJournal).suffix(changed.count), changed)

        let other = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-destination")
        let conflict = try makeSetup(in: other)
        try seedLegacy(in: conflict.roots.legacy)
        try FileManager.default.createDirectory(at: conflict.roots.silowell, withIntermediateDirectories: true)
        let sentinel = conflict.roots.silowell.appendingPathComponent("sentinel.bin")
        try Data("do not replace".utf8).write(to: sentinel)
        XCTAssertThrowsError(try conflict.coordinator(boot: "boot-x").prepare())
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("do not replace".utf8))
        XCTAssertEqual(try Data(contentsOf: conflict.roots.legacy.appendingPathComponent("sort_history.jsonl")), Self.sortJournal)
    }

    func testCorruptJournalAndUntrustedUndoStateStopBeforePublishing() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-corrupt")
        let setup = try makeSetup(in: fixture)
        try FileManager.default.createDirectory(at: setup.roots.legacy, withIntermediateDirectories: true)
        let corrupt = Data("{not json}\n".utf8)
        try corrupt.write(to: setup.roots.legacy.appendingPathComponent("sort_history.jsonl"))
        XCTAssertThrowsError(try setup.coordinator(boot: "boot-1").prepare())
        XCTAssertEqual(try Data(contentsOf: setup.roots.legacy.appendingPathComponent("sort_history.jsonl")), corrupt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: setup.roots.silowell.path))

        let second = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-undo-guard")
        let unsafe = try makeSetup(in: second, trusted: false)
        try seedLegacy(in: unsafe.roots.legacy)
        XCTAssertThrowsError(try unsafe.coordinator(boot: "boot-1").prepare()) {
            XCTAssertEqual($0 as? OfflineDownloadsCutoverCoordinator.Failure, .undoStateUntrusted)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: unsafe.backup.path))
        XCTAssertEqual(try Data(contentsOf: unsafe.roots.legacy.appendingPathComponent("sort_history.jsonl")), Self.sortJournal)
    }

    func testInterruptedFinalCopyResumesWithoutDeletingSourceOrBackup() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-interrupted")
        let setup = try makeSetup(in: fixture)
        try seedLegacy(in: setup.roots.legacy)
        let controller = InterruptController()
        let migration = DownloadsDataMigration(afterCopyingEntry: { _ in
            if controller.shouldInterrupt { throw SyntheticCutoverInterruption() }
        })
        let coordinator = setup.coordinator(boot: "boot-1", migration: migration)
        try coordinator.prepare()
        controller.shouldInterrupt = true
        XCTAssertThrowsError(try setup.coordinator(boot: "boot-2", migration: migration).complete())
        XCTAssertTrue(FileManager.default.fileExists(atPath: setup.roots.legacy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: setup.backup.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: setup.roots.silowell.path))

        controller.shouldInterrupt = false
        try setup.coordinator(boot: "boot-2", migration: migration).complete()
        XCTAssertEqual(try Data(contentsOf: setup.roots.silowell.appendingPathComponent("sort_history.jsonl")), Self.sortJournal)
        XCTAssertEqual(try Data(contentsOf: setup.roots.legacy.appendingPathComponent("sort_history.jsonl")), Self.sortJournal)
    }

    func testMaintenanceArgumentsAreSeparateAndCannotRunInTestMode() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-args")
        let bundle = URL(fileURLWithPath: "/Applications/SiloWell.app")
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", OfflineDownloadsCutoverCommand.prepareArgument],
            bundleURL: bundle, info: [:]
        ))
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", OfflineDownloadsCutoverCommand.prepareArgument,
                        OfflineDownloadsCutoverCommand.confirmationArgument, "--downloads-test-mode"],
            bundleURL: bundle, info: [:]
        ))
        let config = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", OfflineDownloadsCutoverCommand.prepareArgument,
                        OfflineDownloadsCutoverCommand.confirmationArgument],
            bundleURL: bundle, info: [:], homeDirectory: fixture
        )
        XCTAssertEqual(config.offlineDownloadsCutoverMode, .prepare)
        XCTAssertTrue(config.confirmsOfflineDownloadsCutover)
    }

    private static let sortJournal = Data([
        "{\"id\":\"sort-1\",\"event\":\"applied\",\"timestamp\":\"2026-11-02T10:00:00Z\",\"old_name\":\"report.pdf\",\"new_name\":\"Report.pdf\"}",
        "{\"id\":\"clear-1\",\"event\":\"history_cleared\",\"timestamp\":\"2026-11-02T10:01:00Z\"}"
    ].joined(separator: "\n").appending("\n").utf8)

    private func seedLegacy(in root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.sortJournal.write(to: root.appendingPathComponent("sort_history.jsonl"))
        try Data("{\"id\":\"rename-1\",\"event\":\"independent_committed\",\"timestamp\":\"2026-11-02T10:02:00Z\"}\n".utf8)
            .write(to: root.appendingPathComponent("rename_history.jsonl"))
        try Data("unknown bytes".utf8).write(to: root.appendingPathComponent("future-format.bin"))
    }

    private struct Setup {
        let roots: (legacy: URL, silowell: URL)
        let backup: URL
        let record: URL
        let operationLock: URL
        let launchAgents: URL
        let lease: SiloWellInstanceLease
        let trusted: Bool

        func coordinator(
            boot: String,
            confirmed: Bool = true,
            migration: DownloadsDataMigration = DownloadsDataMigration(),
            loginItemIsEnabled: Bool = false,
            undoStateIsTrusted: (() throws -> Bool)? = nil
        ) -> OfflineDownloadsCutoverCoordinator {
            OfflineDownloadsCutoverCoordinator(
                roots: roots, backupRoot: backup, preparationRecordURL: record,
                instanceLease: lease, operationLockURL: operationLock, migration: migration,
                operatorConfirmed: confirmed, currentBootSession: boot,
                launchAgentDirectories: [launchAgents], loginItemIsEnabled: loginItemIsEnabled,
                undoStateIsTrusted: undoStateIsTrusted ?? { trusted }
            )
        }
    }

    private func makeSetup(in fixture: URL, trusted: Bool = true) throws -> Setup {
        let support = fixture.appendingPathComponent("Library/Application Support", isDirectory: true)
        let roots = DownloadsStorageBootstrap.storageRoots(applicationSupport: support)
        let backup = roots.silowell.deletingLastPathComponent()
            .appendingPathComponent("DownloadsAutomation-PreCutoverBackup", isDirectory: true)
        let record = roots.silowell.deletingLastPathComponent()
            .appendingPathComponent("DownloadsMigrationCutover/Prepared.json")
        let lock = fixture.appendingPathComponent("engine-operation.lock")
        let instanceURL = fixture.appendingPathComponent("instance.lock")
        guard case .acquired(let lease) = SiloWellInstanceLease.acquire(lockFileURL: instanceURL) else {
            throw NSError(domain: "OfflineDownloadsCutoverTests", code: 1)
        }
        let launchAgents = fixture.appendingPathComponent("LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: launchAgents, withIntermediateDirectories: true)
        return Setup(roots: roots, backup: backup, record: record, operationLock: lock,
                     launchAgents: launchAgents, lease: lease, trusted: trusted)
    }

    private final class TestDefaultsStore: UserDefaultsMigrationStore {
        private var values: [String: Any] = [:]
        func object(forKey key: String) -> Any? { values[key] }
        func setValue(_ value: Any, forKey key: String) { values[key] = value }
    }

    private final class InterruptController { var shouldInterrupt = false }
    private struct SyntheticCutoverInterruption: Error {}
}
