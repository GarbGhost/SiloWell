import Foundation
import XCTest
@testable import SiloWellApp

final class DownloadsStorageBootstrapTests: XCTestCase {
    func testOrdinaryLaunchNeverFallsBackToLegacyStoreAndCleanInstallSelectsNewStore() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-default")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        try Data("synthetic legacy journal".utf8)
            .write(to: roots.legacy.appendingPathComponent("sort_history.jsonl"))
        let (lease, lockURL) = try instanceLease(in: fixture)
        let bootstrap = DownloadsStorageBootstrap(instanceLease: lease, operationLockURL: lockURL)

        XCTAssertEqual(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .ordinaryLaunch, safetyGate: QuiescentGate()
        ), .blocked(messageKey: "downloads.migration.conflict"))
        XCTAssertEqual(try Data(contentsOf: roots.legacy.appendingPathComponent("sort_history.jsonl")),
                       Data("synthetic legacy journal".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: roots.silowell.path))

        try FileManager.default.removeItem(at: roots.legacy)
        XCTAssertEqual(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .ordinaryLaunch, safetyGate: QuiescentGate()
        ), .selected(roots.silowell))
        XCTAssertFalse(FileManager.default.fileExists(atPath: roots.silowell.path),
                       "A clean install chooses the new location without creating it during bootstrap")
    }

    func testCompletedStoreWithEmptyHistoryAndMissingLegacySelectsNewWithoutCopying() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-empty-history")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        try Data().write(to: roots.legacy.appendingPathComponent("sort_history.jsonl"))

        _ = try DownloadsDataMigration().migrate(from: roots.legacy, to: roots.silowell, using: QuiescentGate())
        try FileManager.default.removeItem(at: roots.legacy)

        var copiedEntries = 0
        let migration = DownloadsDataMigration(afterCopyingEntry: { _ in copiedEntries += 1 })
        let (lease, lockURL) = try instanceLease(in: fixture)
        let bootstrap = DownloadsStorageBootstrap(
            instanceLease: lease, operationLockURL: lockURL, migration: migration
        )
        XCTAssertEqual(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .ordinaryLaunch, safetyGate: QuiescentGate()
        ), .selected(roots.silowell))
        XCTAssertEqual(copiedEntries, 0, "A receipted store is selected without repeating the migration")
        XCTAssertEqual(try Data(contentsOf: roots.silowell.appendingPathComponent("sort_history.jsonl")), Data())
    }

    func testOrdinaryLaunchAfterHistoryResetAndLegacyRemovalAcceptsMissingStaleLockDirectory() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-cleared-locks")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        let journal = roots.legacy.appendingPathComponent("sort_history.jsonl")
        try Data("{\"id\":\"synthetic-operation\",\"event\":\"applied\",\"timestamp\":\"2026-11-03T00:00:00Z\"}\n".utf8)
            .write(to: journal)

        let legacyLocks = roots.legacy.appendingPathComponent(".independent-undo-locks", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyLocks, withIntermediateDirectories: true)
        let lockName = "0123456789abcdef0123456789abcdef.lock"
        let legacyLock = legacyLocks.appendingPathComponent(lockName)
        XCTAssertTrue(FileManager.default.createFile(atPath: legacyLock.path, contents: Data()))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: legacyLock.path)

        _ = try DownloadsDataMigration().migrate(from: roots.legacy, to: roots.silowell, using: QuiescentGate())
        let activeJournal = roots.silowell.appendingPathComponent("sort_history.jsonl")
        XCTAssertEqual(try Data(contentsOf: activeJournal), try Data(contentsOf: journal))
        XCTAssertTrue(FileManager.default.fileExists(atPath:
            roots.silowell.appendingPathComponent(".independent-undo-locks/\(lockName)").path))

        // Model the intentional reset and removal of the retired Tactra store.
        try Data().write(to: activeJournal)
        try FileManager.default.removeItem(at: roots.legacy)
        try FileManager.default.removeItem(at: roots.silowell.appendingPathComponent(
            ".independent-undo-locks", isDirectory: true
        ))

        var copiedEntries = 0
        let migration = DownloadsDataMigration(afterCopyingEntry: { _ in copiedEntries += 1 })
        let (lease, lockURL) = try instanceLease(in: fixture)
        let bootstrap = DownloadsStorageBootstrap(
            instanceLease: lease, operationLockURL: lockURL, migration: migration
        )
        XCTAssertEqual(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .ordinaryLaunch, safetyGate: QuiescentGate()
        ), .selected(roots.silowell))
        XCTAssertEqual(copiedEntries, 0, "A completed store is selected without another migration")
        XCTAssertEqual(try Data(contentsOf: activeJournal), Data())
        XCTAssertFalse(FileManager.default.fileExists(atPath: roots.legacy.path))
    }

    func testOrdinaryLaunchStillBlocksCorruptCompletedStoreAfterLegacyRemoval() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-corrupt-completed")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        try Data("{\"id\":\"synthetic-operation\",\"event\":\"applied\",\"timestamp\":\"2026-11-03T00:00:00Z\"}\n".utf8)
            .write(to: roots.legacy.appendingPathComponent("sort_history.jsonl"))
        _ = try DownloadsDataMigration().migrate(from: roots.legacy, to: roots.silowell, using: QuiescentGate())
        try FileManager.default.removeItem(at: roots.legacy)

        let journal = roots.silowell.appendingPathComponent("sort_history.jsonl")
        let corruptBytes = Data("{broken journal\n".utf8)
        try corruptBytes.write(to: journal)
        var copiedEntries = 0
        let migration = DownloadsDataMigration(afterCopyingEntry: { _ in copiedEntries += 1 })
        let (lease, lockURL) = try instanceLease(in: fixture)
        let bootstrap = DownloadsStorageBootstrap(
            instanceLease: lease, operationLockURL: lockURL, migration: migration
        )

        XCTAssertEqual(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .ordinaryLaunch, safetyGate: QuiescentGate()
        ), .blocked(messageKey: "downloads.migration.conflict"))
        XCTAssertEqual(copiedEntries, 0)
        XCTAssertEqual(try Data(contentsOf: journal), corruptBytes)
    }

    func testControlledMigrationThenNormalLaunchSelectsReceiptAndAllowsRuntimeJournalChanges() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-repeat")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        let downloads = fixture.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try Data("synthetic file for undo".utf8).write(to: downloads.appendingPathComponent("report.pdf"))

        let engineScript = projectRoot.appendingPathComponent("Engine/sort.py")
        let engineEnvironment = try syntheticEngineEnvironment(in: fixture)
        let sourceEngine = SortEngineClient(scriptURL: engineScript,
                                            downloadsDirectory: downloads,
                                            dataDirectory: roots.legacy,
                                            baseEnvironment: engineEnvironment)
        let applyResult = try run(sourceEngine, ["--apply"])
        XCTAssertEqual(applyResult.status, 0, applyResult.output)
        guard applyResult.status == 0 else { return }

        let (lease, lockURL) = try instanceLease(in: fixture)
        let bootstrap = DownloadsStorageBootstrap(instanceLease: lease, operationLockURL: lockURL)
        XCTAssertSelectedNew(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .controlledCutover, safetyGate: QuiescentGate()
        ), roots.silowell)

        let migratedEngine = SortEngineClient(scriptURL: engineScript,
                                              downloadsDirectory: downloads,
                                              dataDirectory: roots.silowell,
                                              baseEnvironment: engineEnvironment)
        let history = try JSONDecoder().decode(
            SortHistoryResponse.self,
            from: Data(try run(migratedEngine, ["--history"]).output.utf8)
        )
        let operationID = try XCTUnwrap(history.operations.first?.id)
        XCTAssertEqual(try run(migratedEngine, ["--independent-toggle", operationID, "location"]).status, 0)
        XCTAssertEqual(try run(migratedEngine, ["--independent-toggle", operationID, "location"]).status, 0)

        let journal = roots.silowell.appendingPathComponent("sort_history.jsonl")
        let appended = Data("{\"id\":\"synthetic-later\",\"event\":\"history_cleared\",\"timestamp\":\"2026-11-02T00:00:00Z\"}\n".utf8)
        let handle = try FileHandle(forWritingTo: journal)
        try handle.seekToEnd()
        try handle.write(contentsOf: appended)
        try handle.close()

        XCTAssertSelectedNew(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .ordinaryLaunch, safetyGate: QuiescentGate()
        ), roots.silowell)
        XCTAssertTrue(try Data(contentsOf: roots.legacy.appendingPathComponent("sort_history.jsonl"))
            .count < (try Data(contentsOf: journal)).count,
            "The old source stays intact while the verified destination journal evolves")
    }

    @MainActor
    func testDownloadsHistoryUsesBootstrapSelectedStoreWithoutTouchingLegacyStore() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-view-route")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        let downloads = fixture.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try Data("route fixture".utf8).write(to: downloads.appendingPathComponent("route.pdf"))
        let engineScript = projectRoot.appendingPathComponent("Engine/sort.py")
        let engineEnvironment = try syntheticEngineEnvironment(in: fixture)
        let oldClient = SortEngineClient(
            scriptURL: engineScript,
            downloadsDirectory: downloads,
            dataDirectory: roots.legacy,
            baseEnvironment: engineEnvironment
        )
        XCTAssertEqual(try run(oldClient, ["--apply"]).status, 0)

        let (lease, lockURL) = try instanceLease(in: fixture)
        let bootstrap = DownloadsStorageBootstrap(instanceLease: lease, operationLockURL: lockURL)
        XCTAssertSelectedNew(bootstrap.resolve(
            legacyRoot: roots.legacy,
            silowellRoot: roots.silowell,
            intent: .controlledCutover,
            safetyGate: QuiescentGate()
        ), roots.silowell)
        XCTAssertSelectedNew(bootstrap.resolve(
            legacyRoot: roots.legacy,
            silowellRoot: roots.silowell,
            intent: .ordinaryLaunch,
            safetyGate: QuiescentGate()
        ), roots.silowell)

        let context = DownloadsRuntimeContext.regular(
            projectRoot: fixture,
            sorterScript: engineScript,
            downloadsDirectory: downloads,
            dataDirectory: roots.silowell,
            temporaryDirectory: fixture.appendingPathComponent("Temp", isDirectory: true)
        )
        let selected = try XCTUnwrap(DownloadsView.engineContext(for: context, realMode: true))
        XCTAssertEqual(selected.dataDirectory.standardizedFileURL, roots.silowell.standardizedFileURL)
        let previewContext = try XCTUnwrap(DownloadsView.engineContext(for: context, realMode: false))
        XCTAssertTrue(previewContext.isIsolatedTest)
        XCTAssertNotEqual(previewContext.dataDirectory.standardizedFileURL, roots.legacy.standardizedFileURL)

        let legacyJournal = roots.legacy.appendingPathComponent("sort_history.jsonl")
        let originalLegacyJournal = try Data(contentsOf: legacyJournal)
        try Data("not-json legacy sentinel\n".utf8).write(to: legacyJournal)
        let selectedJournal = roots.silowell.appendingPathComponent("sort_history.jsonl")
        let selectedJournalBefore = try Data(contentsOf: selectedJournal)
        func downloadsSnapshot() throws -> [String: Data] {
            let enumerator = FileManager.default.enumerator(
                at: downloads, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            )
            var result: [String: Data] = [:]
            while let url = enumerator?.nextObject() as? URL {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values.isRegularFile == true, values.isSymbolicLink != true {
                    result[String(url.path.dropFirst(downloads.path.count + 1))] = try Data(contentsOf: url)
                }
            }
            return result
        }
        let downloadsBefore = try downloadsSnapshot()

        let client = SortEngineClient(context: selected)
        let result = try run(client, ["--history"])
        XCTAssertEqual(result.status, 0, result.output)
        let history = try JSONDecoder().decode(SortHistoryResponse.self, from: Data(result.output.utf8))
        XCTAssertEqual(history.operations.first?.oldName, "route.pdf")
        XCTAssertEqual(try Data(contentsOf: selectedJournal), selectedJournalBefore)
        XCTAssertEqual(try Data(contentsOf: legacyJournal), Data("not-json legacy sentinel\n".utf8))
        XCTAssertNotEqual(originalLegacyJournal, try Data(contentsOf: legacyJournal))
        XCTAssertEqual(try downloadsSnapshot(), downloadsBefore)
    }

    @MainActor
    func testClosedProductionGateBlocksWithoutPublishingOrCreatingWatcher() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-blocked")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        let payload = Data("source remains untouched".utf8)
        try payload.write(to: roots.legacy.appendingPathComponent("opaque.bin"))
        let (lease, lockURL) = try instanceLease(in: fixture)
        let gate = ProductionDownloadsMigrationSafetyGate(instanceLease: lease, operationLockURL: lockURL)
        let bootstrap = DownloadsStorageBootstrap(instanceLease: lease, operationLockURL: lockURL)

        XCTAssertEqual(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .controlledCutover, safetyGate: gate
        ), .blocked(messageKey: "downloads.migration.legacyEngineUnproven"))
        XCTAssertEqual(try Data(contentsOf: roots.legacy.appendingPathComponent("opaque.bin")), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: roots.silowell.path))

        let state = awaitStateWithoutContext()
        XCTAssertNil(state.context)
        XCTAssertNil(state.liveDownloadsWatcher)
        XCTAssertNil(state.sandboxWatcher)
        XCTAssertNil(state.appsInventory)
    }

    func testControlledModeResumesOnlyMigratorsValidatedStaging() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-resume")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        let payload = Data("synthetic resumable payload".utf8)
        try payload.write(to: roots.legacy.appendingPathComponent("state.bin"))
        let interrupted = DownloadsDataMigration(afterCopyingEntry: { _ in throw SyntheticMigrationInterruption() })
        XCTAssertThrowsError(try interrupted.migrate(
            from: roots.legacy, to: roots.silowell, using: QuiescentGate()
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: roots.silowell.path))

        let (lease, lockURL) = try instanceLease(in: fixture)
        let bootstrap = DownloadsStorageBootstrap(instanceLease: lease, operationLockURL: lockURL)
        XCTAssertSelectedNew(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .controlledCutover, safetyGate: QuiescentGate()
        ), roots.silowell)
        XCTAssertEqual(try Data(contentsOf: roots.silowell.appendingPathComponent("state.bin")), payload)
        XCTAssertEqual(try Data(contentsOf: roots.legacy.appendingPathComponent("state.bin")), payload)
    }

    func testOrdinaryLaunchBlocksWhenLegacySourceChangedAfterReceipt() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-source-drift")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        let source = roots.legacy.appendingPathComponent("state.bin")
        try Data("original".utf8).write(to: source)
        _ = try DownloadsDataMigration().migrate(
            from: roots.legacy, to: roots.silowell, using: QuiescentGate()
        )
        try Data("legacy writer appeared".utf8).write(to: source)

        let (lease, lockURL) = try instanceLease(in: fixture)
        let bootstrap = DownloadsStorageBootstrap(instanceLease: lease, operationLockURL: lockURL)
        XCTAssertEqual(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .ordinaryLaunch, safetyGate: QuiescentGate()
        ), .blocked(messageKey: "downloads.migration.conflict"))
        XCTAssertEqual(try Data(contentsOf: source), Data("legacy writer appeared".utf8))
        XCTAssertEqual(try Data(contentsOf: roots.silowell.appendingPathComponent("state.bin")), Data("original".utf8))
    }

    func testBusyOperationLockBlocksSelectionAndDoesNotCallMigrationGate() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-lock-busy")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        try Data("legacy".utf8).write(to: roots.legacy.appendingPathComponent("state.bin"))
        let (lease, lockURL) = try instanceLease(in: fixture)
        let operationLease = try DownloadsMigrationOperationLease(lockURL: lockURL)
        let gate = RecordingGate()
        let bootstrap = DownloadsStorageBootstrap(instanceLease: lease, operationLockURL: lockURL)

        XCTAssertEqual(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .controlledCutover, safetyGate: gate
        ), .blocked(messageKey: "downloads.migration.engineBusy"))
        XCTAssertEqual(gate.callCount, 0)
        XCTAssertEqual(try Data(contentsOf: roots.legacy.appendingPathComponent("state.bin")), Data("legacy".utf8))
        withExtendedLifetime(operationLease) {}
    }

    func testUnconfirmedDestinationAndIncompleteStageBlockBeforeRuntimeSelection() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-conflict")
        let roots = roots(in: fixture)
        try FileManager.default.createDirectory(at: roots.legacy, withIntermediateDirectories: true)
        try Data("legacy".utf8).write(to: roots.legacy.appendingPathComponent("state.bin"))
        try FileManager.default.createDirectory(at: roots.silowell, withIntermediateDirectories: true)
        try Data("unrelated".utf8).write(to: roots.silowell.appendingPathComponent("sentinel.bin"))
        let (lease, lockURL) = try instanceLease(in: fixture)
        let bootstrap = DownloadsStorageBootstrap(instanceLease: lease, operationLockURL: lockURL)

        XCTAssertEqual(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .ordinaryLaunch, safetyGate: QuiescentGate()
        ), .blocked(messageKey: "downloads.migration.conflict"))

        try FileManager.default.removeItem(at: roots.silowell)
        let parent = roots.silowell.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: parent.appendingPathComponent(DownloadsDataMigration.stagingDirectoryName, isDirectory: true),
            withIntermediateDirectories: false
        )
        XCTAssertEqual(bootstrap.resolve(
            legacyRoot: roots.legacy, silowellRoot: roots.silowell,
            intent: .ordinaryLaunch, safetyGate: QuiescentGate()
        ), .blocked(messageKey: "downloads.migration.conflict"))
    }

    func testCutoverArgumentIsRejectedInReviewAndTestModes() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "storage-bootstrap-argument")
        let reviewBundle = project.appendingPathComponent("Tests/DownloadsSandbox/Review/SiloWell.app")
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.downloadsStorageCutoverArgument],
            bundleURL: reviewBundle,
            info: [SiloWellLaunchConfiguration.reviewKey: true]
        ))
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", "--downloads-test-mode", SiloWellLaunchConfiguration.downloadsStorageCutoverArgument],
            bundleURL: URL(fileURLWithPath: "/SyntheticHome/Applications/SiloWell.app"),
            info: [:], homeDirectory: project
        ))

        let regular = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.downloadsStorageCutoverArgument],
            bundleURL: URL(fileURLWithPath: "/SyntheticHome/Applications/SiloWell.app"),
            info: [:], homeDirectory: project
        )
        XCTAssertTrue(regular.requestsDownloadsStorageCutover,
                      "The flag only requests the controlled path; the production gate remains authoritative")
    }

    private var projectRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func roots(in fixture: URL) -> (legacy: URL, silowell: URL) {
        let support = fixture.appendingPathComponent("Library/Application Support", isDirectory: true)
        return DownloadsStorageBootstrap.storageRoots(applicationSupport: support)
    }

    private func instanceLease(in fixture: URL) throws -> (SiloWellInstanceLease, URL) {
        let lock = fixture.appendingPathComponent("instance.lock")
        guard case .acquired(let lease) = SiloWellInstanceLease.acquire(lockFileURL: lock) else {
            throw NSError(domain: "DownloadsStorageBootstrapTests", code: 1)
        }
        return (lease, fixture.appendingPathComponent("engine-operation.lock"))
    }

    private func syntheticEngineEnvironment(in fixture: URL) throws -> [String: String] {
        let temporary = fixture.appendingPathComponent("Temp", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        var environment = ProcessInfo.processInfo.environment
        environment["TMPDIR"] = temporary.path
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["SMART_DOWNLOADS_PROJECT_ROOT"] = projectRoot.path
        return environment
    }

    @MainActor
    private func awaitStateWithoutContext() -> DownloadsApplicationState {
        DownloadsApplicationState(context: nil)
    }

    private func XCTAssertSelectedNew(_ outcome: DownloadsStorageBootstrap.Outcome, _ url: URL,
                                      file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(outcome, .selected(url), file: file, line: line)
    }

    private func run(_ client: SortEngineClient, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = client.makeProcess(arguments: arguments)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

private struct SyntheticMigrationInterruption: Error {}

private struct QuiescentGate: DownloadsDataMigrationSafetyGate {
    func withQuiescentDownloads<T>(_ operation: () throws -> T) throws -> T { try operation() }
}

private final class RecordingGate: DownloadsDataMigrationSafetyGate {
    private(set) var callCount = 0
    func withQuiescentDownloads<T>(_ operation: () throws -> T) throws -> T {
        callCount += 1
        return try operation()
    }
}
