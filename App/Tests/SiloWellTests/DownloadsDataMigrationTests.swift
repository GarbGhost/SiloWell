import Foundation
import XCTest
@testable import SiloWellApp

final class DownloadsDataMigrationTests: XCTestCase {
    private let projectRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    func testMigrationPreservesHistoryUndoRedoAndSourceBytes() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-undo")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        let downloads = fixture.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)

        let payload = Data("synthetic migration payload".utf8)
        try payload.write(to: downloads.appendingPathComponent("migration-report.pdf"))
        let engine = SortEngineClient(
            scriptURL: projectRoot.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: source
        )
        XCTAssertEqual(try run(engine, ["--apply"]).status, 0)
        let journal = source.appendingPathComponent("sort_history.jsonl")
        let sourceJournalBytes = try Data(contentsOf: journal)
        let originalFile = downloads.appendingPathComponent("migration-report.pdf")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalFile.path))

        let migrator = DownloadsDataMigration()
        let firstResult = try migrator.migrate(from: source, to: destination, using: QuiescentGate())
        guard case .migrated(let fileCount, let directoryCount) = firstResult else {
            return XCTFail("Первый запуск должен завершить миграцию")
        }
        XCTAssertGreaterThanOrEqual(fileCount, 1)
        XCTAssertEqual(try Data(contentsOf: journal), sourceJournalBytes)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("sort_history.jsonl")), sourceJournalBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalFile.path) == false)
        XCTAssertEqual(
            try migrator.migrate(from: source, to: destination, using: QuiescentGate()),
            .alreadyMigrated(fileCount: fileCount, directoryCount: directoryCount)
        )

        let migratedEngine = SortEngineClient(
            scriptURL: projectRoot.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: destination
        )
        let history = try JSONDecoder().decode(
            SortHistoryResponse.self,
            from: Data(try run(migratedEngine, ["--history"]).output.utf8)
        )
        let operation = try XCTUnwrap(history.operations.first)
        let movedFile = downloads.appendingPathComponent("Документы/migration-report.pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedFile.path))
        XCTAssertEqual(try Data(contentsOf: movedFile), payload)

        XCTAssertEqual(try run(migratedEngine, ["--independent-toggle", operation.id, "location"]).status, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalFile.path))
        XCTAssertEqual(try Data(contentsOf: originalFile), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: movedFile.path))

        XCTAssertEqual(try run(migratedEngine, ["--independent-toggle", operation.id, "location"]).status, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalFile.path))
        XCTAssertEqual(try Data(contentsOf: movedFile), payload)
        XCTAssertEqual(try Data(contentsOf: journal), sourceJournalBytes)
    }

    func testHistoryClearedBoundarySurvivesMigrationAndBlocksOldUndo() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-clear")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        let downloads = fixture.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try Data("synthetic clear boundary".utf8).write(to: downloads.appendingPathComponent("boundary.pdf"))
        let engine = SortEngineClient(
            scriptURL: projectRoot.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: source
        )
        XCTAssertEqual(try run(engine, ["--apply"]).status, 0)
        let beforeClear = try JSONDecoder().decode(
            SortHistoryResponse.self,
            from: Data(try run(engine, ["--history"]).output.utf8)
        )
        let operationID = try XCTUnwrap(beforeClear.operations.first?.id)
        XCTAssertEqual(try run(engine, ["--clear-history"]).status, 0)
        let sourceJournal = try Data(contentsOf: source.appendingPathComponent("sort_history.jsonl"))
        XCTAssertTrue(String(decoding: sourceJournal, as: UTF8.self).contains("history_cleared"))

        _ = try DownloadsDataMigration().migrate(from: source, to: destination, using: QuiescentGate())
        let migratedEngine = SortEngineClient(
            scriptURL: projectRoot.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: destination
        )
        let historyAfterMigration = try run(migratedEngine, ["--history"])
        XCTAssertEqual(historyAfterMigration.status, 0)
        XCTAssertTrue(try JSONDecoder().decode(
            SortHistoryResponse.self,
            from: Data(historyAfterMigration.output.utf8)
        ).operations.isEmpty)
        XCTAssertEqual(try run(migratedEngine, ["--undo", operationID]).status, 1)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("sort_history.jsonl")), sourceJournal)
    }

    func testInterruptedCopyCanResumeWithoutChangingSource() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-resume")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("first".utf8).write(to: source.appendingPathComponent("one.bin"))
        try Data("second".utf8).write(to: source.appendingPathComponent("two.bin"))
        let originalOne = try Data(contentsOf: source.appendingPathComponent("one.bin"))
        let originalTwo = try Data(contentsOf: source.appendingPathComponent("two.bin"))
        var shouldInterrupt = true
        let interrupted = DownloadsDataMigration { _ in
            if shouldInterrupt {
                shouldInterrupt = false
                throw SyntheticInterruption()
            }
        }
        XCTAssertThrowsError(try interrupted.migrate(from: source, to: destination, using: QuiescentGate()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let staging = fixture.appendingPathComponent("SiloWell", isDirectory: true)
            .appendingPathComponent(DownloadsDataMigration.stagingDirectoryName, isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("one.bin")), originalOne)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("two.bin")), originalTwo)

        let result = try DownloadsDataMigration().migrate(from: source, to: destination, using: QuiescentGate())
        guard case .migrated = result else { return XCTFail("Повторный запуск должен завершить миграцию") }
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("one.bin")), originalOne)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("two.bin")), originalTwo)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("one.bin")), originalOne)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("two.bin")), originalTwo)
    }

    func testCompletedMigrationAcceptsAppendedDestinationSortHistoryAndKeepsSourceBytes() throws {
        let (fixture, source, destination) = try migrationRoots(prefix: "data-migration-repeat-sort-journal")
        let journal = source.appendingPathComponent("sort_history.jsonl")
        let original = Data(journalRecord(id: "original", event: "history_cleared").utf8)
        try original.write(to: journal)
        let migrator = DownloadsDataMigration()
        _ = try migrator.migrate(from: source, to: destination, using: QuiescentGate())

        let destinationJournal = destination.appendingPathComponent("sort_history.jsonl")
        let appended = Data(journalRecord(id: "new-event", event: "history_cleared").utf8)
        let handle = try FileHandle(forWritingTo: destinationJournal)
        try handle.seekToEnd()
        try handle.write(contentsOf: appended)
        try handle.close()

        let result = try migrator.migrate(from: source, to: destination, using: QuiescentGate())
        guard case .alreadyMigrated = result else { return XCTFail("Опубликованный результат должен распознаваться") }
        XCTAssertEqual(try Data(contentsOf: journal), original)
        XCTAssertEqual(try Data(contentsOf: destinationJournal), original + appended)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.path))
    }

    func testCompletedMigrationAcceptsUpdatedDestinationRenameHistory() throws {
        let (_, source, destination) = try migrationRoots(prefix: "data-migration-repeat-rename-journal")
        let journal = source.appendingPathComponent("rename_history.jsonl")
        let original = Data(journalRecord(id: "initial-rename", event: "history_cleared").utf8)
        try original.write(to: journal)
        let migrator = DownloadsDataMigration()
        _ = try migrator.migrate(from: source, to: destination, using: QuiescentGate())

        let destinationJournal = destination.appendingPathComponent("rename_history.jsonl")
        let appended = Data(journalRecord(id: "later-rename", event: "history_cleared").utf8)
        let handle = try FileHandle(forWritingTo: destinationJournal)
        try handle.seekToEnd()
        try handle.write(contentsOf: appended)
        try handle.close()

        guard case .alreadyMigrated = try migrator.migrate(from: source, to: destination, using: QuiescentGate()) else {
            return XCTFail("Изменение нового журнала переименований не должно выглядеть конфликтом")
        }
        XCTAssertEqual(try Data(contentsOf: journal), original)
        XCTAssertEqual(try Data(contentsOf: destinationJournal), original + appended)
    }

    func testCompletedMigrationAcceptsEngineUndoRedoLockArtifacts() throws {
        let (fixture, source, destination) = try migrationRoots(prefix: "data-migration-engine-locks")
        let downloads = fixture.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let payload = Data("synthetic undo redo payload".utf8)
        try payload.write(to: downloads.appendingPathComponent("engine-lock-test.pdf"))
        let sourceEngine = SortEngineClient(
            scriptURL: projectRoot.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: source
        )
        XCTAssertEqual(try run(sourceEngine, ["--apply"]).status, 0)
        let sourceJournal = try Data(contentsOf: source.appendingPathComponent("sort_history.jsonl"))
        let migrator = DownloadsDataMigration()
        _ = try migrator.migrate(from: source, to: destination, using: QuiescentGate())

        let migratedEngine = SortEngineClient(
            scriptURL: projectRoot.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: destination
        )
        let history = try JSONDecoder().decode(
            SortHistoryResponse.self,
            from: Data(try run(migratedEngine, ["--history"]).output.utf8)
        )
        let operation = try XCTUnwrap(history.operations.first)
        XCTAssertEqual(try run(migratedEngine, ["--independent-toggle", operation.id, "location"]).status, 0)
        XCTAssertEqual(try run(migratedEngine, ["--independent-toggle", operation.id, "location"]).status, 0)

        let lockDirectory = destination.appendingPathComponent(".independent-undo-locks", isDirectory: true)
        let lockFiles = try FileManager.default.contentsOfDirectory(at: lockDirectory, includingPropertiesForKeys: nil)
        XCTAssertEqual(lockFiles.map(\.lastPathComponent), ["\(operation.id).lock"])
        XCTAssertEqual(try Data(contentsOf: lockFiles[0]), Data())
        guard case .alreadyMigrated = try migrator.migrate(from: source, to: destination, using: QuiescentGate()) else {
            return XCTFail("Engine undo/redo artifacts must not invalidate a completed migration")
        }
        try FileManager.default.removeItem(at: lockFiles[0])
        guard case .alreadyMigrated = try migrator.migrate(from: source, to: destination, using: QuiescentGate()) else {
            return XCTFail("Removing a stale manifest-confirmed empty Engine lock must preserve a completed migration")
        }
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("sort_history.jsonl")), sourceJournal)
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("Документы/engine-lock-test.pdf").path))
        XCTAssertEqual(try Data(contentsOf: downloads.appendingPathComponent("Документы/engine-lock-test.pdf")), payload)
    }

    func testCompletedMigrationAcceptsOnlyIsolatedRuntimeDirectoryScaffolding() throws {
        let (_, source, destination) = try migrationRoots(prefix: "data-migration-runtime")
        let migrator = DownloadsDataMigration()
        _ = try migrator.migrate(from: source, to: destination, using: QuiescentGate())

        let runtimeRoot = destination.appendingPathComponent("Runtime", isDirectory: true)
        let runtime = try DownloadsRuntimeContext.isolatedTest(
            projectRoot: runtimeRoot,
            sorterScript: projectRoot.appendingPathComponent("Engine/sort.py")
        )
        XCTAssertEqual(runtime.downloadsDirectory, runtimeRoot.appendingPathComponent("Tests/DownloadsSandbox/Downloads", isDirectory: true))
        guard case .alreadyMigrated = try migrator.migrate(from: source, to: destination, using: QuiescentGate()) else {
            return XCTFail("Штатная структура изолированного Runtime должна быть допустима")
        }

        let unexpectedData = runtime.dataDirectory.appendingPathComponent("unexpected.bin")
        try Data("must remain a conflict".utf8).write(to: unexpectedData)
        XCTAssertThrowsError(try migrator.migrate(from: source, to: destination, using: QuiescentGate())) { error in
            XCTAssertEqual(error as? DownloadsDataMigration.MigrationError,
                           .destinationChanged("Runtime/Tests/DownloadsSandbox/Data/unexpected.bin"))
        }
        XCTAssertEqual(try Data(contentsOf: unexpectedData), Data("must remain a conflict".utf8))
    }

    func testUnexpectedIndependentLockArtifactStillRequiresResolution() throws {
        let (fixture, source, destination) = try migrationRoots(prefix: "data-migration-lock-conflict")
        let downloads = fixture.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try Data("synthetic lock conflict".utf8).write(to: downloads.appendingPathComponent("lock-conflict.pdf"))
        let engine = SortEngineClient(
            scriptURL: projectRoot.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: source
        )
        XCTAssertEqual(try run(engine, ["--apply"]).status, 0)
        _ = try DownloadsDataMigration().migrate(from: source, to: destination, using: QuiescentGate())
        let lockDirectory = destination.appendingPathComponent(".independent-undo-locks", isDirectory: true)
        try FileManager.default.createDirectory(at: lockDirectory, withIntermediateDirectories: true)
        let unexpectedLock = lockDirectory.appendingPathComponent("unexpected.tmp")
        try Data("not an Engine lock".utf8).write(to: unexpectedLock)

        XCTAssertThrowsError(try DownloadsDataMigration().migrate(from: source, to: destination, using: QuiescentGate())) { error in
            XCTAssertEqual(error as? DownloadsDataMigration.MigrationError,
                           .destinationChanged(".independent-undo-locks/unexpected.tmp"))
        }
        XCTAssertEqual(try Data(contentsOf: unexpectedLock), Data("not an Engine lock".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("sort_history.jsonl").path))
    }

    func testCompletedMigrationIsRecognizedWhenLegacyDirectoryIsMissing() throws {
        let (_, source, destination) = try migrationRoots(prefix: "data-migration-missing-source")
        let sourceBytes = Data("immutable legacy content".utf8)
        try sourceBytes.write(to: source.appendingPathComponent("state.bin"))
        let migrator = DownloadsDataMigration()
        _ = try migrator.migrate(from: source, to: destination, using: QuiescentGate())
        try FileManager.default.removeItem(at: source)

        guard case .alreadyMigrated = try migrator.migrate(from: source, to: destination, using: QuiescentGate()) else {
            return XCTFail("Проверенная завершённая миграция должна распознаваться без старого каталога")
        }
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("state.bin")), sourceBytes)
    }

    func testLegacyJournalChangedAfterMigrationRequiresResolution() throws {
        let (_, source, destination) = try migrationRoots(prefix: "data-migration-legacy-diverged")
        let journal = source.appendingPathComponent("sort_history.jsonl")
        let original = Data(journalRecord(id: "before", event: "history_cleared").utf8)
        try original.write(to: journal)
        let migrator = DownloadsDataMigration()
        _ = try migrator.migrate(from: source, to: destination, using: QuiescentGate())

        let appended = Data(journalRecord(id: "legacy-later", event: "history_cleared").utf8)
        let handle = try FileHandle(forWritingTo: journal)
        try handle.seekToEnd()
        try handle.write(contentsOf: appended)
        try handle.close()

        XCTAssertThrowsError(try migrator.migrate(from: source, to: destination, using: QuiescentGate())) { error in
            XCTAssertEqual(error as? DownloadsDataMigration.MigrationError,
                           .legacySourceChangedAfterMigration("source tree changed after migration"))
        }
        XCTAssertEqual(try Data(contentsOf: journal), original + appended)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("sort_history.jsonl")), original)
    }

    func testDestinationWithoutMigrationManifestIsNeverAccepted() throws {
        let (_, source, destination) = try migrationRoots(prefix: "data-migration-unconfirmed-destination")
        try Data("legacy".utf8).write(to: source.appendingPathComponent("state.bin"))
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let sentinel = Data("unrelated existing destination".utf8)
        try sentinel.write(to: destination.appendingPathComponent("sentinel.bin"))

        XCTAssertThrowsError(try DownloadsDataMigration().migrate(from: source, to: destination, using: QuiescentGate())) { error in
            XCTAssertEqual(error as? DownloadsDataMigration.MigrationError, .destinationAlreadyExists)
        }
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("sentinel.bin")), sentinel)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("state.bin")), Data("legacy".utf8))
    }

    func testTamperedCompletionManifestIsRejectedWithoutChangingJournals() throws {
        let (_, source, destination) = try migrationRoots(prefix: "data-migration-tampered-manifest")
        let journal = source.appendingPathComponent("sort_history.jsonl")
        let sourceBytes = Data(journalRecord(id: "history", event: "history_cleared").utf8)
        try sourceBytes.write(to: journal)
        let migrator = DownloadsDataMigration()
        _ = try migrator.migrate(from: source, to: destination, using: QuiescentGate())

        let manifestURL = destination.appendingPathComponent(DownloadsDataMigration.manifestName)
        let manifest = try String(contentsOf: manifestURL, encoding: .utf8)
        let tampered = manifest.replacingOccurrences(of: "complete", with: "copying")
        XCTAssertNotEqual(manifest, tampered)
        try Data(tampered.utf8).write(to: manifestURL, options: .atomic)

        XCTAssertThrowsError(try migrator.migrate(from: source, to: destination, using: QuiescentGate())) { error in
            XCTAssertEqual(error as? DownloadsDataMigration.MigrationError, .invalidManifest)
        }
        XCTAssertEqual(try Data(contentsOf: journal), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("sort_history.jsonl")), sourceBytes)
    }

    func testUnfinishedStagingIsNotTreatedAsCompletedDestination() throws {
        let (_, source, destination) = try migrationRoots(prefix: "data-migration-unfinished-stage")
        try Data("one".utf8).write(to: source.appendingPathComponent("one.bin"))
        let interrupted = DownloadsDataMigration(afterCopyingEntry: { _ in throw SyntheticInterruption() })

        XCTAssertThrowsError(try interrupted.migrate(from: source, to: destination, using: QuiescentGate()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(DownloadsDataMigration.stagingDirectoryName, isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("one.bin")), Data("one".utf8))
    }

    func testCorruptJSONLIsRejectedBeforeStaging() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-corrupt")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("{broken json}\n".utf8).write(to: source.appendingPathComponent("sort_history.jsonl"))
        XCTAssertThrowsError(try DownloadsDataMigration().migrate(from: source, to: destination, using: QuiescentGate())) { error in
            guard case DownloadsDataMigration.MigrationError.corruptJournal("sort_history.jsonl", 1) = error else {
                return XCTFail("Получена неожиданная ошибка: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("sort_history.jsonl")), Data("{broken json}\n".utf8))
    }

    func testExistingDestinationConflictIsNeverOverwritten() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-conflict")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let sourceBytes = Data("source".utf8)
        let destinationBytes = Data("existing destination".utf8)
        try sourceBytes.write(to: source.appendingPathComponent("state.bin"))
        try destinationBytes.write(to: destination.appendingPathComponent("state.bin"))

        XCTAssertThrowsError(try DownloadsDataMigration().migrate(from: source, to: destination, using: QuiescentGate())) { error in
            XCTAssertEqual(error as? DownloadsDataMigration.MigrationError, .destinationAlreadyExists)
        }
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("state.bin")), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("state.bin")), destinationBytes)
    }

    func testUnknownFilesNestedDirectoriesAndMetadataArePreserved() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-unknown")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        let nested = source.appendingPathComponent("Unknown/Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let bytes = Data([0, 1, 2, 255, 10])
        let unknown = nested.appendingPathComponent("opaque.dat")
        try bytes.write(to: unknown)
        try FileManager.default.setAttributes([
            .posixPermissions: NSNumber(value: 0o640),
            .modificationDate: Date(timeIntervalSince1970: 1_700_000_000)
        ], ofItemAtPath: unknown.path)
        let sourceAttributes = try FileManager.default.attributesOfItem(atPath: unknown.path)

        _ = try DownloadsDataMigration().migrate(from: source, to: destination, using: QuiescentGate())
        let copied = destination.appendingPathComponent("Unknown/Nested/opaque.dat")
        let copiedAttributes = try FileManager.default.attributesOfItem(atPath: copied.path)
        XCTAssertEqual(try Data(contentsOf: copied), bytes)
        XCTAssertEqual((copiedAttributes[.posixPermissions] as? NSNumber)?.uint16Value,
                       (sourceAttributes[.posixPermissions] as? NSNumber)?.uint16Value)
        XCTAssertEqual(copiedAttributes[.modificationDate] as? Date, sourceAttributes[.modificationDate] as? Date)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Unknown/Nested", isDirectory: true).path))
        XCTAssertEqual(try Data(contentsOf: unknown), bytes)
    }

    func testActiveOperationsGatePreventsAnyFilesystemChange() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-active")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("synthetic".utf8).write(to: source.appendingPathComponent("state.bin"))
        let gate = ActiveOperationsGate()

        XCTAssertThrowsError(try DownloadsDataMigration().migrate(from: source, to: destination, using: gate)) { error in
            XCTAssertEqual(error as? DownloadsDataMigration.MigrationError, .activeOperations)
        }
        XCTAssertEqual(gate.operationCalls, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.appendingPathComponent("SiloWell").path))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("state.bin")), Data("synthetic".utf8))
    }

    func testSymbolicLinkFailsClosedWithoutTouchingTarget() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-symlink")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let externalSynthetic = fixture.appendingPathComponent("external-synthetic.txt")
        let bytes = Data("synthetic target".utf8)
        try bytes.write(to: externalSynthetic)
        try FileManager.default.createSymbolicLink(
            at: source.appendingPathComponent("linked.txt"),
            withDestinationURL: externalSynthetic
        )

        XCTAssertThrowsError(try DownloadsDataMigration().migrate(from: source, to: destination, using: QuiescentGate()))
        XCTAssertEqual(try Data(contentsOf: externalSynthetic), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testDestinationParentReplacedBySymlinkAfterOpenFailsBeforeWritingOutsideParent() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-parent-race")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destinationParent = fixture.appendingPathComponent("SiloWell", isDirectory: true)
        let destination = destinationParent.appendingPathComponent("DownloadsAutomation", isDirectory: true)
        let external = fixture.appendingPathComponent("External", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let sourceBytes = Data("source remains".utf8)
        try sourceBytes.write(to: source.appendingPathComponent("state.bin"))
        let externalSentinel = external.appendingPathComponent("sentinel.txt")
        let sentinelBytes = Data("outside destination parent".utf8)
        try sentinelBytes.write(to: externalSentinel)
        let movedParent = fixture.appendingPathComponent("SiloWell-original", isDirectory: true)

        let migrator = DownloadsDataMigration(afterOpeningRoots: {
            try FileManager.default.moveItem(at: destinationParent, to: movedParent)
            try FileManager.default.createSymbolicLink(at: destinationParent, withDestinationURL: external)
        })
        XCTAssertThrowsError(try migrator.migrate(from: source, to: destination, using: QuiescentGate()))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("state.bin")), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: externalSentinel), sentinelBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: external.appendingPathComponent(DownloadsDataMigration.stagingDirectoryName).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: external.appendingPathComponent("DownloadsAutomation").path))
    }

    func testSourceFileChangedConcurrentlyFailsWithoutPublishingAndKeepsNewSourceBytes() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-source-race")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let first = Data("first".utf8)
        let originalSecond = Data("second-original".utf8)
        let concurrentSecond = Data("second-concurrent-update".utf8)
        try first.write(to: source.appendingPathComponent("one.bin"))
        let secondURL = source.appendingPathComponent("two.bin")
        try originalSecond.write(to: secondURL)
        let migrator = DownloadsDataMigration(afterCopyingEntry: { path in
            if path == "two.bin" { try concurrentSecond.write(to: secondURL, options: .atomic) }
        })

        XCTAssertThrowsError(try migrator.migrate(from: source, to: destination, using: QuiescentGate()))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("one.bin")), first)
        XCTAssertEqual(try Data(contentsOf: secondURL), concurrentSecond)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testConcurrentDestinationCreationIsNeverReplacedByPublication() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-destination-race")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("source".utf8).write(to: source.appendingPathComponent("state.bin"))
        let sentinel = Data("created concurrently".utf8)
        let migrator = DownloadsDataMigration(beforePublication: {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            try sentinel.write(to: destination.appendingPathComponent("sentinel.bin"))
        })

        XCTAssertThrowsError(try migrator.migrate(from: source, to: destination, using: QuiescentGate())) { error in
            XCTAssertEqual(error as? DownloadsDataMigration.MigrationError, .destinationAlreadyExists)
        }
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("state.bin")), Data("source".utf8))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("sentinel.bin")), sentinel)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("state.bin").path))
    }

    func testStageNameReplacedBySymlinkCannotPublishUnverifiedDirectory() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-stage-race")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let parent = fixture.appendingPathComponent("SiloWell", isDirectory: true)
        let destination = parent.appendingPathComponent("DownloadsAutomation", isDirectory: true)
        let external = fixture.appendingPathComponent("External", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let sourceBytes = Data("source remains".utf8)
        let sentinel = Data("unverified external directory".utf8)
        try sourceBytes.write(to: source.appendingPathComponent("state.bin"))
        try sentinel.write(to: external.appendingPathComponent("sentinel.bin"))
        let stage = parent.appendingPathComponent(DownloadsDataMigration.stagingDirectoryName, isDirectory: true)
        let displacedStage = fixture.appendingPathComponent("displaced-stage", isDirectory: true)
        let migrator = DownloadsDataMigration(beforePublication: {
            try FileManager.default.moveItem(at: stage, to: displacedStage)
            try FileManager.default.createSymbolicLink(at: stage, withDestinationURL: external)
        })

        XCTAssertThrowsError(try migrator.migrate(from: source, to: destination, using: QuiescentGate()))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("state.bin")), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: external.appendingPathComponent("sentinel.bin")), sentinel)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: displacedStage.path))
    }

    func testSourceRootSymlinkCannotEscapeSyntheticFixtureTree() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-root-escape")
        let target = fixture.appendingPathComponent("ExternalSource", isDirectory: true)
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("external synthetic data".utf8).write(to: target.appendingPathComponent("state.bin"))
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: target)

        XCTAssertThrowsError(try DownloadsDataMigration().migrate(from: source, to: destination, using: QuiescentGate()))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("state.bin")), Data("external synthetic data".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testSourceFileReplacedBySymlinkAfterInventoryIsNotRead() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "data-migration-file-symlink-race")
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        let externalFile = fixture.appendingPathComponent("external-synthetic.bin")
        let sourceFile = source.appendingPathComponent("state.bin")
        let movedSourceFile = fixture.appendingPathComponent("original-state.bin")
        let sourceBytes = Data("original source".utf8)
        let externalBytes = Data("must not be copied through symlink".utf8)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try sourceBytes.write(to: sourceFile)
        try externalBytes.write(to: externalFile)
        let migrator = DownloadsDataMigration(afterSourceInventory: {
            try FileManager.default.moveItem(at: sourceFile, to: movedSourceFile)
            try FileManager.default.createSymbolicLink(at: sourceFile, withDestinationURL: externalFile)
        })

        XCTAssertThrowsError(try migrator.migrate(from: source, to: destination, using: QuiescentGate()))
        XCTAssertEqual(try Data(contentsOf: movedSourceFile), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: externalFile), externalBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("state.bin").path))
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

    private func migrationRoots(prefix: String) throws -> (fixture: URL, source: URL, destination: URL) {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: prefix)
        let source = fixture.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true)
        let destination = fixture.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        return (fixture, source, destination)
    }

    private func journalRecord(id: String, event: String) -> String {
        "{\"id\":\"\(id)\",\"event\":\"\(event)\",\"timestamp\":\"2026-11-02T00:00:00Z\"}\n"
    }

}

private struct QuiescentGate: DownloadsDataMigrationSafetyGate {
    func withQuiescentDownloads<T>(_ operation: () throws -> T) throws -> T { try operation() }
}

private final class ActiveOperationsGate: DownloadsDataMigrationSafetyGate {
    private(set) var operationCalls = 0

    func withQuiescentDownloads<T>(_ operation: () throws -> T) throws -> T {
        operationCalls += 1
        throw DownloadsDataMigration.MigrationError.activeOperations
    }
}

private struct SyntheticInterruption: Error {}
