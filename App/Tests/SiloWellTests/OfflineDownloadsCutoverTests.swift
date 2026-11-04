import Foundation
import XCTest
import ServiceManagement
import CryptoKit
@testable import SiloWellApp

final class OfflineDownloadsCutoverTests: XCTestCase {
    func testCrossBootComparisonAllowsOnlyDeviceWithExactObservedValues() throws {
        let prepared = DownloadsDataMigration.Entry(path: "sort_history.jsonl", kind: .file, byteCount: 42,
            sha256: String(repeating: "a", count: 64), permissions: 0o600, modificationTime: 1000,
            sourceDevice: 16777230, sourceInode: 55, sourceChangeTime: 1001, sourceLinkCount: 1)
        var row = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(prepared)) as? [String: Any])
        row["sourceDevice"] = UInt64(16777231)
        func entry(_ row: [String: Any]) throws -> DownloadsDataMigration.Entry {
            try JSONDecoder().decode(DownloadsDataMigration.Entry.self, from: JSONSerialization.data(withJSONObject: row))
        }
        let current = try entry(row)
        let comparison = try XCTUnwrap(DownloadsDataMigration.SourceComparison.afterConfirmedReboot(
            preparedBootSession: "1793425844:23498", currentBootSession: "1793690432:123456"))
        XCTAssertTrue(DownloadsDataMigration.sourceEntriesMatch([prepared], [current], comparison: comparison))
        XCTAssertFalse(DownloadsDataMigration.sourceEntriesMatch([prepared], [current], comparison: .strict))
        XCTAssertNil(DownloadsDataMigration.SourceComparison.afterConfirmedReboot(preparedBootSession: "1793425844:23498", currentBootSession: "1793425844:23498"))
        XCTAssertNil(DownloadsDataMigration.SourceComparison.afterConfirmedReboot(preparedBootSession: "same", currentBootSession: "different"))
        XCTAssertNil(DownloadsDataMigration.SourceComparison.afterConfirmedReboot(preparedBootSession: "", currentBootSession: "new"))
        XCTAssertNil(DownloadsDataMigration.SourceComparison.afterConfirmedReboot(preparedBootSession: "old", currentBootSession: " "))
        for invalid in ["1793425844:1000000", "0:0", "1793425844:-1", " 1793425844:23498", "1793425844:023498", "not-a-boot-id"] {
            XCTAssertNil(DownloadsDataMigration.SourceComparison.afterConfirmedReboot(preparedBootSession: invalid, currentBootSession: "1793690432:123456"), invalid)
        }
        let changes: [(String, Any)] = [("path", "other.jsonl"), ("kind", "directory"), ("byteCount", 43),
            ("sha256", String(repeating: "b", count: 64)), ("permissions", 0o400), ("modificationTime", 1002),
            ("sourceInode", 56), ("sourceChangeTime", 1002), ("sourceLinkCount", 2)]
        for (key, value) in changes {
            var changed = row; changed[key] = value
            XCTAssertFalse(DownloadsDataMigration.sourceEntriesMatch([prepared], [try entry(changed)], comparison: comparison), key)
        }
        XCTAssertFalse(DownloadsDataMigration.sourceEntriesMatch([prepared], [], comparison: comparison))
        XCTAssertFalse(DownloadsDataMigration.sourceEntriesMatch([prepared], [current, current], comparison: comparison))
        XCTAssertFalse(DownloadsDataMigration.sourceEntriesMatch([prepared, prepared], [current, current], comparison: comparison))
    }

    func testCrossBootCompleteRejectsSourceAndBackupChanges() throws {
        for scenario in ["hash", "size", "mtime", "ctime", "inode", "permissions", "links", "added", "removed", "receipt", "backup", "backup-valid-journal", "destination", "during-verification"] {
            let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "cross-boot-" + scenario)
            let setup = try makeSetup(in: root)
            try seedLegacy(in: setup.roots.legacy)
            try setup.coordinator(boot: "boot-before").prepare()
            try simulatePreparedDevice(setup)
            let file = setup.roots.legacy.appendingPathComponent("future-format.bin")
            let original = try Data(contentsOf: file)
            switch scenario {
            case "hash": try Data(repeating: 98, count: original.count).write(to: file)
            case "size": try (original + Data([0])).write(to: file)
            case "mtime": try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
            case "ctime":
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                try original.write(to: file)
                try FileManager.default.setAttributes([.modificationDate: try XCTUnwrap(attributes[.modificationDate])], ofItemAtPath: file.path)
            case "inode": try original.write(to: file, options: .atomic)
            case "permissions": try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
            case "links": try FileManager.default.linkItem(at: file, to: root.appendingPathComponent("extra-hardlink"))
            case "added": try Data("added".utf8).write(to: setup.roots.legacy.appendingPathComponent("extra.bin"))
            case "removed": try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("preserved-removed.bin"))
            case "receipt": try Data("broken receipt".utf8).write(to: setup.backup.appendingPathComponent(DownloadsDataMigration.completionReceiptName))
            case "backup": try Data("changed backup".utf8).write(to: setup.backup.appendingPathComponent("future-format.bin"))
            case "backup-valid-journal":
                let journal = setup.backup.appendingPathComponent("sort_history.jsonl")
                let data = try Data(contentsOf: journal)
                try (data + Self.sortJournal).write(to: journal)
            case "destination":
                try FileManager.default.createDirectory(at: setup.roots.silowell, withIntermediateDirectories: false)
                try Data("keep destination".utf8).write(to: setup.roots.silowell.appendingPathComponent("sentinel"))
            default: break
            }
            let sourceBefore = try cutoverFileBytes(setup.roots.legacy)
            let backupBefore = try cutoverFileBytes(setup.backup)
            var mutated = false
            let migrator = DownloadsDataMigration(afterSourceInventory: {
                if scenario == "during-verification", !mutated {
                    mutated = true; try Data("concurrent write".utf8).write(to: file)
                }
            })
            XCTAssertThrowsError(try setup.coordinator(boot: "boot-after", migration: migrator).complete(), scenario)
            XCTAssertEqual(try cutoverFileBytes(setup.backup), backupBefore, scenario)
            if scenario == "during-verification" {
                XCTAssertTrue(mutated)
                XCTAssertEqual(try Data(contentsOf: file), Data("concurrent write".utf8))
            } else { XCTAssertEqual(try cutoverFileBytes(setup.roots.legacy), sourceBefore, scenario) }
            if scenario == "destination" {
                XCTAssertEqual(try Data(contentsOf: setup.roots.silowell.appendingPathComponent("sentinel")), Data("keep destination".utf8))
            } else { XCTAssertFalse(FileManager.default.fileExists(atPath: setup.roots.silowell.path), scenario) }
        }
    }

    // Only synthetic fixture metadata is rewritten: this models a receipt
    // captured before a volume's dev_t changed. Production formats/code are used.
    private struct DeviceFixtureManifest: Codable {
        let formatVersion: Int
        let state: String
        let sourceFingerprint: String
        let entries: [DownloadsDataMigration.Entry]
    }

    private func simulatePreparedDevice(_ setup: Setup) throws {
        let manifestURL = setup.backup.appendingPathComponent(DownloadsDataMigration.manifestName)
        let receiptURL = setup.backup.appendingPathComponent(DownloadsDataMigration.completionReceiptName)
        let manifest = try JSONDecoder().decode(DeviceFixtureManifest.self, from: Data(contentsOf: manifestURL))
        let currentDevice = try XCTUnwrap(manifest.entries.first?.sourceDevice)
        let historicalDevice: UInt64 = currentDevice == 16777230 ? 16777231 : 16777230
        print("CROSS_BOOT_DEVICE_FIXTURE=\(historicalDevice)->\(currentDevice)")
        let entries = manifest.entries.map { old in
            DownloadsDataMigration.Entry(path: old.path, kind: old.kind, byteCount: old.byteCount, sha256: old.sha256,
                permissions: old.permissions, modificationTime: old.modificationTime, sourceDevice: historicalDevice,
                sourceInode: old.sourceInode, sourceChangeTime: old.sourceChangeTime, sourceLinkCount: old.sourceLinkCount)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        let fingerprint = try hash(encoder.encode(entries))
        let data = try encoder.encode(DeviceFixtureManifest(formatVersion: manifest.formatVersion, state: manifest.state, sourceFingerprint: fingerprint, entries: entries))
        var receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        receipt["sourceFingerprint"] = fingerprint; receipt["manifestSHA256"] = hash(data)
        let receiptData = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: setup.record)) as? [String: Any])
        record["backupReceiptSHA256"] = hash(receiptData)
        try data.write(to: manifestURL); try receiptData.write(to: receiptURL)
        try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]).write(to: setup.record)
        XCTAssertThrowsError(try DownloadsDataMigration().inspectStore(from: setup.roots.legacy, to: setup.backup))
    }

    private func simulatePublishedDeviceChange(in root: URL) throws {
        let manifestURL = root.appendingPathComponent(DownloadsDataMigration.manifestName)
        let receiptURL = root.appendingPathComponent(DownloadsDataMigration.completionReceiptName)
        let manifest = try JSONDecoder().decode(DeviceFixtureManifest.self, from: Data(contentsOf: manifestURL))
        let currentDevice = try XCTUnwrap(manifest.entries.first?.sourceDevice)
        let changedDevice: UInt64 = currentDevice == 16777230 ? 16777231 : 16777230
        let entries = manifest.entries.map { old in
            DownloadsDataMigration.Entry(path: old.path, kind: old.kind, byteCount: old.byteCount, sha256: old.sha256,
                permissions: old.permissions, modificationTime: old.modificationTime, sourceDevice: changedDevice,
                sourceInode: old.sourceInode, sourceChangeTime: old.sourceChangeTime, sourceLinkCount: old.sourceLinkCount)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        let fingerprint = try hash(encoder.encode(entries))
        let manifestData = try encoder.encode(DeviceFixtureManifest(
            formatVersion: manifest.formatVersion, state: manifest.state,
            sourceFingerprint: fingerprint, entries: entries
        ))
        var receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        receipt["sourceFingerprint"] = fingerprint
        receipt["manifestSHA256"] = hash(manifestData)
        let receiptData = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
        try manifestData.write(to: manifestURL)
        try receiptData.write(to: receiptURL)
    }

    private func syntheticBootSession(_ boot: String) -> String {
        let hex = SHA256.hash(data: Data(boot.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let value = UInt64(hex, radix: 16)!
        return "\(1_000_000_000 + value % 1_000_000_000):\((value / 1_000_000_000) % 1_000_000)"
    }

    func testEndToEndCoordinatorWithEngineHistoryUndoRedoAndRestart() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-e2e-engine")
        let setup = try makeSetup(in: root)
        try FileManager.default.createDirectory(at: setup.roots.legacy, withIntermediateDirectories: true)
        let downloads = root.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let payload = Data("synthetic offline cutover payload\n".utf8)
        try payload.write(to: downloads.appendingPathComponent("migration-report.pdf"))
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func client(_ data: URL) -> SortEngineClient {
            SortEngineClient(scriptURL: project.appendingPathComponent("Engine/sort.py"),
                             downloadsDirectory: downloads, dataDirectory: data)
        }
        let oldEngine = client(setup.roots.legacy)
        _ = try runSandboxEngine(oldEngine, ["--apply"])
        let oldHistory = try JSONDecoder().decode(SortHistoryResponse.self, from: runSandboxEngine(oldEngine, ["--history"]))
        let id = try XCTUnwrap(oldHistory.operations.first?.id)
        _ = try runSandboxEngine(oldEngine, ["--independent-rename", id, "Renamed-report.pdf"])
        let sourceBytes = try cutoverFileBytes(setup.roots.legacy)
        XCTAssertFalse(sourceBytes.isEmpty)
        let (runner, _) = syntheticAuditRunner(userID: getuid(), currentPID: getpid())
        let audit = { try OfflineDownloadsCutoverSystemAudit.verify(legacyStore: setup.roots.legacy, commandRunner: runner) }
        var ordinaryLaunchCopies = 0
        func coordinator(_ boot: String, migration: DownloadsDataMigration = DownloadsDataMigration()) -> OfflineDownloadsCutoverCoordinator {
            setup.coordinator(boot: boot, migration: migration, loginItemAssessment: .indeterminate(.notFound), verifyIndependentSystemState: audit)
        }
        func selected(at boot: String) -> DownloadsStorageBootstrap.Outcome {
            let currentBootSession = syntheticBootSession(boot)
            let bootstrap = DownloadsStorageBootstrap(
                instanceLease: setup.lease, operationLockURL: setup.operationLock,
                migration: DownloadsDataMigration(afterCopyingEntry: { _ in ordinaryLaunchCopies += 1 })
            )
            return bootstrap.resolve(
                legacyRoot: setup.roots.legacy, silowellRoot: setup.roots.silowell, intent: .ordinaryLaunch,
                safetyGate: ProductionDownloadsMigrationSafetyGate(instanceLease: setup.lease, operationLockURL: setup.operationLock),
                sourceComparison: {
                    OfflineDownloadsCutoverCoordinator.sourceComparisonForOrdinaryLaunch(
                        roots: setup.roots, backupRoot: setup.backup,
                        preparationRecordURL: setup.record, currentBootSession: currentBootSession
                    )
                })
        }
        try coordinator("boot-before").prepare()
        XCTAssertEqual(
            selected(at: "boot-before"),
            .blocked(messageKey: "downloads.migration.conflict"),
            "An ordinary launch must not fall back to the legacy store while cutover is pending"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: setup.roots.silowell.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: setup.record.path))
        guard case .completedMigration = try DownloadsDataMigration().inspectStore(from: setup.roots.legacy, to: setup.backup) else {
            return XCTFail("Prepared backup must have a verified completion receipt")
        }
        try simulatePreparedDevice(setup)
        XCTAssertThrowsError(try coordinator("boot-before").complete())
        let backupBytes = try cutoverFileBytes(setup.backup)
        for (path, bytes) in sourceBytes { XCTAssertEqual(backupBytes[path], bytes, path) }

        try coordinator("boot-after").complete()
        let postCutoverComparison = OfflineDownloadsCutoverCoordinator.sourceComparisonForOrdinaryLaunch(
            roots: setup.roots, backupRoot: setup.backup, preparationRecordURL: setup.record,
            currentBootSession: syntheticBootSession("boot-after")
        )
        XCTAssertNoThrow(try DownloadsDataMigration().inspectStore(
            from: setup.roots.legacy, to: setup.backup, sourceComparison: postCutoverComparison
        ), "The persisted preparation evidence must authorize the narrow cross-boot comparison")
        XCTAssertEqual(selected(at: "boot-after"), .selected(setup.roots.silowell))
        let copiedBytes = try cutoverFileBytes(setup.roots.silowell)
        for (path, bytes) in sourceBytes { XCTAssertEqual(copiedBytes[path], bytes, path) }
        let newEngine = client(setup.roots.silowell)
        let migratedHistory = try JSONDecoder().decode(SortHistoryResponse.self, from: runSandboxEngine(newEngine, ["--history"]))
        XCTAssertEqual(migratedHistory.operations.map(\.id), oldHistory.operations.map(\.id))
        let renamed = downloads.appendingPathComponent("Документы/Renamed-report.pdf")
        XCTAssertEqual(try Data(contentsOf: renamed), payload)
        _ = try runSandboxEngine(newEngine, ["--independent-toggle", id, "location"])
        XCTAssertEqual(try Data(contentsOf: downloads.appendingPathComponent("Renamed-report.pdf")), payload)
        _ = try runSandboxEngine(newEngine, ["--independent-toggle", id, "location"])
        XCTAssertEqual(try Data(contentsOf: renamed), payload)
        _ = try runSandboxEngine(newEngine, ["--independent-toggle", id, "name"])
        XCTAssertEqual(try Data(contentsOf: downloads.appendingPathComponent("Документы/migration-report.pdf")), payload)
        _ = try runSandboxEngine(newEngine, ["--independent-toggle", id, "name"])
        XCTAssertEqual(try Data(contentsOf: renamed), payload)
        let liveBeforeRepeat = try cutoverFileBytes(setup.roots.silowell)
        var copiedAgain = 0
        try coordinator("boot-after", migration: DownloadsDataMigration(afterCopyingEntry: { _ in copiedAgain += 1 })).complete()
        XCTAssertEqual(copiedAgain, 0)
        XCTAssertEqual(try cutoverFileBytes(setup.roots.silowell), liveBeforeRepeat)
        XCTAssertEqual(selected(at: "boot-after"), .selected(setup.roots.silowell))
        XCTAssertEqual(selected(at: "boot-after"), .selected(setup.roots.silowell))

        try simulatePublishedDeviceChange(in: setup.roots.silowell)
        XCTAssertEqual(selected(at: "boot-next"), .selected(setup.roots.silowell))
        let historyAfterNextBoot = try JSONDecoder().decode(
            SortHistoryResponse.self, from: runSandboxEngine(newEngine, ["--history"])
        )
        XCTAssertTrue(historyAfterNextBoot.operations.contains { $0.id == id })
        _ = try runSandboxEngine(newEngine, ["--independent-toggle", id, "location"])
        XCTAssertEqual(try Data(contentsOf: downloads.appendingPathComponent("Renamed-report.pdf")), payload)
        _ = try runSandboxEngine(newEngine, ["--independent-toggle", id, "location"])
        XCTAssertEqual(try Data(contentsOf: renamed), payload)

        _ = try runSandboxEngine(newEngine, ["--clear-history"])
        let cleared = try JSONDecoder().decode(SortHistoryResponse.self, from: runSandboxEngine(newEngine, ["--history"]))
        XCTAssertTrue(cleared.operations.isEmpty)
        XCTAssertEqual(selected(at: "boot-next"), .selected(setup.roots.silowell))
        XCTAssertEqual(ordinaryLaunchCopies, 0, "Ordinary launches must select the receipted store without copying again")
        XCTAssertEqual(try cutoverFileBytes(setup.roots.legacy), sourceBytes)
        XCTAssertEqual(try cutoverFileBytes(setup.backup), backupBytes)
        XCTAssertEqual(try Data(contentsOf: renamed), payload)
    }

    func testEndToEndPreparedCutoverRefusesCorruptionSourceChangeAndDestinationConflict() throws {
        for scenario in ["backup", "source", "destination"] {
            let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-e2e-failure-" + scenario)
            let setup = try makeSetup(in: root)
            try seedLegacy(in: setup.roots.legacy)
            try setup.coordinator(boot: "boot-before").prepare()
            if scenario == "backup" {
                try Data("corrupt journal\n".utf8).write(to: setup.backup.appendingPathComponent("sort_history.jsonl"))
            } else if scenario == "source" {
                try Data("changed source bytes".utf8).write(to: setup.roots.legacy.appendingPathComponent("future-format.bin"))
            } else {
                try FileManager.default.createDirectory(at: setup.roots.silowell, withIntermediateDirectories: false)
                try Data("destination must survive".utf8).write(to: setup.roots.silowell.appendingPathComponent("sentinel"))
            }
            let source = try cutoverFileBytes(setup.roots.legacy)
            let backup = try cutoverFileBytes(setup.backup)
            XCTAssertThrowsError(try setup.coordinator(boot: "boot-after").complete(), scenario)
            XCTAssertEqual(try cutoverFileBytes(setup.roots.legacy), source, scenario)
            XCTAssertEqual(try cutoverFileBytes(setup.backup), backup, scenario)
            if scenario == "destination" {
                XCTAssertEqual(try Data(contentsOf: setup.roots.silowell.appendingPathComponent("sentinel")), Data("destination must survive".utf8))
            } else {
                XCTAssertFalse(FileManager.default.fileExists(atPath: setup.roots.silowell.path), scenario)
            }
        }
    }

    private func runSandboxEngine(_ client: SortEngineClient, _ arguments: [String]) throws -> Data {
        let process = client.makeProcess(arguments: arguments)
        let output = Pipe()
        process.standardOutput = output; process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "SyntheticCutoverEngine", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)])
        }
        return data
    }

    private func cutoverFileBytes(_ root: URL) throws -> [String: Data] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var result: [String: Data] = [:]
        for case let file as URL in enumerator {
            if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                result[String(file.path.dropFirst(root.path.count + 1))] = try Data(contentsOf: file)
            }
        }
        return result
    }

    private func auditProcessFixture(executable: String, command: String) throws {
        let pid = getpid()
        let (runner, _) = syntheticAuditRunner(
            userID: getuid(), currentPID: pid,
            processOutput: "\(pid) diagnostic\n987654 \(command)",
            processExecutableOutput: "\(pid) diagnostic\n987654 \(executable)")
        try OfflineDownloadsCutoverSystemAudit.verify(
            legacyStore: URL(fileURLWithPath: "/synthetic/legacy/Data"), commandRunner: runner)
    }

    func testProcessAuditRecognizesActualAppExecutablesRegardlessOfArguments() {
        for executable in ["/Applications/SiloWell.app/Contents/MacOS/SiloWell",
                           "/Applications/.Tactra.app/Contents/MacOS/Tactra",
                           "/Volumes/Review Apps/SiloWell.app/Contents/MacOS/SiloWell",
                           "/Developer/Build/SiloWell"] {
            XCTAssertThrowsError(try auditProcessFixture(executable: executable, command: "renamed-argv0 --diagnose"))
        }
    }

    func testProcessAuditRecognizesNamedEngineScriptsAndModules() {
        for command in ["/usr/bin/python3 -B /Applications/SiloWell.app/Contents/Resources/Engine/sort.py --apply",
                        "/usr/bin/python3 -I -X dev /Review Apps/Tactra.app/Contents/Resources/Engine/safe_rename.py",
                        "/usr/bin/python3 -m Engine.independent_history",
                        "/usr/bin/python3 /other/script.py --data /synthetic/legacy/Data",
                        "/usr/bin/python3 -c runpy.run_path('/old/Engine/sort.py')",
                        "/usr/bin/python3 -m other.module --data /synthetic/legacy/Data"] {
            XCTAssertThrowsError(try auditProcessFixture(executable: "/usr/bin/python3", command: command))
        }
    }

    func testProcessAuditIgnoresPathsMentionedByUnrelatedExecutablesAndInlineText() {
        for (executable, command) in [
            ("/bin/zsh", "zsh -lc echo /Applications/SiloWell.app/Contents/MacOS/SiloWell; echo /Developer/Tactra/Engine/sort.py"),
            ("/bin/echo", "echo /synthetic/legacy/Data /Engine/sort.py"),
            ("/usr/bin/python3", "python3 -c print('/Applications/SiloWell.app/Contents/MacOS/SiloWell')"),
            ("/usr/bin/python3", "python3 /other/harmless.py --note SiloWell"),
            ("/Applications/Other.app/Contents/MacOS/Other", "Other /Applications/SiloWell.app/Contents/MacOS/SiloWell")
        ] {
            XCTAssertNoThrow(try auditProcessFixture(executable: executable, command: command))
        }
    }

    func testUnavailableOrAmbiguousExecutableSnapshotFailsClosed() throws {
        let pid = getpid()
        for snapshot in ["", "malformed", "987654 /bin/echo", "\(pid) diagnostic\n\(pid) duplicate"] {
            let (runner, _) = syntheticAuditRunner(userID: getuid(), currentPID: pid, processExecutableOutput: snapshot)
            XCTAssertThrowsError(try OfflineDownloadsCutoverSystemAudit.verify(
                legacyStore: URL(fileURLWithPath: "/synthetic/legacy/Data"), commandRunner: runner))
        }
        let (runner, _) = syntheticAuditRunner(
            userID: getuid(), currentPID: pid,
            processOutput: "\(pid) diagnostic",
            processExecutableOutput: "\(pid) diagnostic\n987654 /usr/bin/python3")
        XCTAssertThrowsError(try OfflineDownloadsCutoverSystemAudit.verify(
            legacyStore: URL(fileURLWithPath: "/synthetic/legacy/Data"), commandRunner: runner))
    }

    func testEmptyXMLAndBinaryPlistsAllowContinuedScanning() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "empty-launch-plists")
        for (name, format) in [("com.google.keystone.xpcservice", PropertyListSerialization.PropertyListFormat.xml),
                               ("com.local.smartdownloads", .binary)] {
            try PropertyListSerialization.data(fromPropertyList: [String: String](), format: format, options: 0)
                .write(to: root.appendingPathComponent(name + ".plist"))
        }
        let normal = root.appendingPathComponent("normal.plist")
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.example.normal", "Program": "/usr/bin/true"], format: .xml, options: 0).write(to: normal)
        XCTAssertEqual(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [root]), [])
        let dangerous = root.appendingPathComponent("sorter.plist")
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.local.smartdownloads", "Program": "/usr/bin/true"], format: .xml, options: 0).write(to: dangerous)
        XCTAssertEqual(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [root]), [dangerous.path])
    }

    func testOnlyEmptyDictionaryBypassesLabelRequirement() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "nonempty-launch-plists")
        let file = root.appendingPathComponent("fixture.plist")
        let invalid: [Any] = [["Other": "value"], ["ProgramArguments": ["/usr/bin/true"]],
                              ["Label": ""], ["Label": 42], [String](), "not a dictionary"]
        for value in invalid {
            try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0).write(to: file)
            XCTAssertThrowsError(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [root]))
        }
        try Data("broken plist".utf8).write(to: file)
        XCTAssertThrowsError(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [root]))
        try PropertyListSerialization.data(fromPropertyList: [String: String](), format: .xml, options: 0).write(to: file)
        let linkRoot = root.appendingPathComponent("Links")
        try FileManager.default.createDirectory(at: linkRoot, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: linkRoot.appendingPathComponent("empty.plist"), withDestinationURL: file)
        XCTAssertThrowsError(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [linkRoot]))
        XCTAssertThrowsError(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [root], readData: { _ in
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        }))
    }

    func testNotFoundGateWithEmptyPlistsRequiresCleanIndependentAudit() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "empty-plist-notfound")
        let setup = try makeSetup(in: root)
        for (name, format) in [("xml", PropertyListSerialization.PropertyListFormat.xml), ("binary", .binary)] {
            try PropertyListSerialization.data(fromPropertyList: [String: String](), format: format, options: 0)
                .write(to: setup.launchAgents.appendingPathComponent(name + ".plist"))
        }
        let (runner, calls) = syntheticAuditRunner(userID: getuid(), currentPID: getpid())
        let gate = OfflineDownloadsCutoverGate(
            instanceLease: setup.lease, operationLockURL: setup.operationLock,
            phase: .prepare, operatorConfirmed: true, preparedBootSession: nil, currentBootSession: "fixture-boot",
            launchAgentDirectories: [setup.launchAgents], loginItemAssessment: .indeterminate(.notFound),
            verifyIndependentSystemState: {
                try OfflineDownloadsCutoverSystemAudit.verify(legacyStore: setup.roots.legacy, commandRunner: runner)
            }, validateBeforeMigration: {})
        var reached = false
        try gate.withQuiescentDownloads { reached = true }
        XCTAssertTrue(reached)
        XCTAssertEqual(calls().count, 7)
    }

    func testProductionPlistScopeIncludesAllThirdPartyDirectoriesOnly() {
        let paths = OfflineDownloadsCutoverGate.thirdPartyLaunchAgentDirectories(
            homeDirectory: URL(fileURLWithPath: "/SyntheticHome"))
        XCTAssertEqual(paths.map(\.path), ["/SyntheticHome/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"])
    }

    func testSystemPlistFormatsStayOutsideScanAndNotFoundGateCanSucceed() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-system-boundary")
        let setup = try makeSetup(in: root)
        let fm = FileManager.default
        let home = root.appendingPathComponent("Home")
        let local = root.appendingPathComponent("Library")
        let directories = OfflineDownloadsCutoverGate.thirdPartyLaunchAgentDirectories(
            homeDirectory: home, localLibraryDirectory: local)
        for directory in directories { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
        let system = root.appendingPathComponent("System/Library")
        let agents = system.appendingPathComponent("LaunchAgents")
        let daemons = system.appendingPathComponent("LaunchDaemons")
        for directory in [agents, daemons] { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
        let apple = agents.appendingPathComponent("com.apple.FolderActionsDispatcher.plist")
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.apple.FolderActionsDispatcher"], format: .binary, options: 0).write(to: apple)
        try fm.linkItem(at: apple, to: root.appendingPathComponent("second-hardlink"))
        let cryptex = root.appendingPathComponent("System/Cryptexes/App/System/Library/LaunchAgents")
        try fm.createDirectory(at: cryptex, withIntermediateDirectories: true)
        let target = cryptex.appendingPathComponent("com.apple.webinspectord.plist")
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.apple.webinspectord"], format: .xml, options: 0).write(to: target)
        try fm.createSymbolicLink(at: agents.appendingPathComponent("com.apple.webinspectord.plist"), withDestinationURL: target)
        try PropertyListSerialization.data(fromPropertyList: ["Configuration": ["Limit": 42]], format: .xml, options: 0)
            .write(to: daemons.appendingPathComponent("com.apple.jetsamproperties.Mac.plist"))
        XCTAssertEqual(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: directories, readData: {
            XCTFail("Empty third-party roots must not read any system plist: \($0)")
            return try Data(contentsOf: $0)
        }), [])
        let (runner, calls) = syntheticAuditRunner(userID: getuid(), currentPID: getpid())
        let gate = OfflineDownloadsCutoverGate(
            instanceLease: setup.lease, operationLockURL: setup.operationLock,
            phase: .prepare, operatorConfirmed: true, preparedBootSession: nil, currentBootSession: "synthetic-boot",
            launchAgentDirectories: directories, loginItemAssessment: .indeterminate(.notFound),
            verifyIndependentSystemState: {
                try OfflineDownloadsCutoverSystemAudit.verify(legacyStore: setup.roots.legacy, commandRunner: runner)
            }, validateBeforeMigration: {})
        var reached = false
        try gate.withQuiescentDownloads { reached = true }
        XCTAssertTrue(reached)
        XCTAssertEqual(calls().count, 7, "BTM, system/gui launchd, disabled state, exact service and processes remain mandatory")
    }

    func testEveryThirdPartyRootScansAppleNamedJobsAndRejectsSymlinks() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-third-party-boundary")
        let directories = OfflineDownloadsCutoverGate.thirdPartyLaunchAgentDirectories(
            homeDirectory: root.appendingPathComponent("Home"), localLibraryDirectory: root.appendingPathComponent("Library"))
        let fm = FileManager.default
        let dangerous = try PropertyListSerialization.data(fromPropertyList: [
            "Label": "com.apple.synthetic", "ProgramArguments": ["/usr/bin/python3", "/old/com.local.smartdownloads/sort.py"]
        ], format: .xml, options: 0)
        var expected: [String] = []
        for directory in directories {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let plist = directory.appendingPathComponent("com.apple.synthetic.plist")
            try dangerous.write(to: plist)
            expected.append(plist.path)
        }
        XCTAssertEqual(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: directories), expected.sorted())
        for directory in directories {
            let links = directory.appendingPathComponent("LinkFixtures")
            try fm.createDirectory(at: links, withIntermediateDirectories: false)
            try fm.createSymbolicLink(at: links.appendingPathComponent("com.apple.link.plist"),
                                     withDestinationURL: directory.appendingPathComponent("com.apple.synthetic.plist"))
            XCTAssertThrowsError(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [links]))
        }
    }

    func testUnavailableIndependentChecksBlockNotFoundGateBeforeOperation() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-independent-failure")
        let setup = try makeSetup(in: root)
        for failing in ["dumpbtm", "print", "print-disabled", "-ww"] {
            let (runner, _) = syntheticAuditRunner(userID: getuid(), currentPID: getpid(), failingCommand: failing)
            let gate = OfflineDownloadsCutoverGate(
                instanceLease: setup.lease, operationLockURL: setup.operationLock,
                phase: .prepare, operatorConfirmed: true, preparedBootSession: nil, currentBootSession: "synthetic-boot",
                launchAgentDirectories: [setup.launchAgents], loginItemAssessment: .indeterminate(.notFound),
                verifyIndependentSystemState: {
                    try OfflineDownloadsCutoverSystemAudit.verify(legacyStore: setup.roots.legacy, commandRunner: runner)
                }, validateBeforeMigration: { XCTFail("Unavailable \(failing) reached validation") })
            XCTAssertThrowsError(try gate.withQuiescentDownloads {
                XCTFail("Unavailable \(failing) reached operation")
            })
        }
    }

    func testFolderActionsDispatcherHardLinkedPlistIsReadAndScanned() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "folder-actions-hardlink")
        let agents = root.appendingPathComponent("LaunchAgents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: false)
        let plist = agents.appendingPathComponent("com.apple.FolderActionsDispatcher.plist")
        // Synthetic copy of the relevant system plist fields; no system mutation.
        let contents: [String: Any] = [
            "Label": "com.apple.FolderActionsDispatcher",
            "ProgramArguments": ["/System/Library/CoreServices/FolderActionsDispatcher.app/Contents/MacOS/FolderActionsDispatcher", "launchd"],
            "MachServices": ["com.apple.FolderActionsDispatcher.XPCService": true],
            "KeepAlive": true, "RunAtLoad": true, "EnableTransactions": true, "ProcessType": "Interactive"
        ]
        try PropertyListSerialization.data(fromPropertyList: contents, format: .binary, options: 0).write(to: plist)
        try FileManager.default.linkItem(at: plist, to: root.appendingPathComponent("second-link"))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: plist.path)[.referenceCount] as? NSNumber)?.intValue, 2)
        var reads = 0
        XCTAssertEqual(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [agents], readData: {
            reads += 1
            return try Data(contentsOf: $0)
        }), [])
        XCTAssertEqual(reads, 1)
        // Even an Apple-looking label is no exemption from the content checks.
        var unsafe = contents
        unsafe["ProgramArguments"] = ["/usr/bin/python3", "/old/com.local.smartdownloads/sort.py"]
        try PropertyListSerialization.data(fromPropertyList: unsafe, format: .xml, options: 0).write(to: plist)
        XCTAssertEqual(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [agents]), [plist.path])
    }

    func testLaunchPlistFailuresKeepSpecificReasonAndFailClosed() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-plist-failures")
        let plist = root.appendingPathComponent("third-party.plist")
        func assertFailure(_ reason: String, readData: (URL) throws -> Data = { try Data(contentsOf: $0) }) {
            XCTAssertThrowsError(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [root], readData: readData)) {
                let message = $0.localizedDescription
                XCTAssertTrue(message.contains(plist.path), message)
                XCTAssertTrue(message.contains(reason), message)
            }
        }
        try Data("invalid plist".utf8).write(to: plist)
        assertFailure("plist decode failed")
        try PropertyListSerialization.data(fromPropertyList: ["Program": "/usr/bin/true"], format: .xml, options: 0).write(to: plist)
        assertFailure("Label")
        try PropertyListSerialization.data(fromPropertyList: ["Label": 42], format: .xml, options: 0).write(to: plist)
        assertFailure("Label")
        assertFailure("read failed") { _ in
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        }
    }

    func testRealLaunchctl113DiagnosticAllowsOnlyExactServiceAndDomain() throws {
        let diagnostic = "Could not find service \"com.local.smartdownloads\" in domain for user gui: 501"
        func audit(_ text: String, status: Int32 = 113) throws {
            let (runner, _) = syntheticAuditRunner(
                userID: 501, currentPID: getpid(),
                legacyServiceStatus: status, legacyServiceOutput: text)
            try OfflineDownloadsCutoverSystemAudit.verify(
                legacyStore: URL(fileURLWithPath: "/synthetic/legacy/Data"),
                userID: 501, currentPID: getpid(), commandRunner: runner)
        }
        for text in [diagnostic, "Bad request.\n" + diagnostic + "\n",
                     " \r\n Bad request. \r\n  " + diagnostic + "  \r\n",
                     diagnostic.replacingOccurrences(of: " ", with: "\t"),
                     diagnostic + "\nBad request."] {
            XCTAssertNoThrow(try audit(text), text)
        }
        for text in ["", "Bad request.", "Could not find service",
                     diagnostic.replacingOccurrences(of: "smartdownloads", with: "other"),
                     diagnostic.replacingOccurrences(of: "501", with: "502"),
                     diagnostic.replacingOccurrences(of: "user gui", with: "system"),
                     diagnostic + "\n" + diagnostic,
                     "Bad request.\nBad request.\n" + diagnostic,
                     diagnostic + "\nPermission denied",
                     diagnostic + "\nCould not find service \"other\"",
                     diagnostic.replacingOccurrences(of: "smartdownloads\"", with: "smartdownloads.extra\"")] {
            XCTAssertThrowsError(try audit(text), text)
        }
        XCTAssertThrowsError(try audit(diagnostic, status: 5))
        XCTAssertThrowsError(try audit(diagnostic, status: 0))
    }

    func testLaunchctlDiagnosticOnStderrIsCapturedAndValidated() throws {
        // Synthetic command only: no launchctl, BTM, or system preferences access.
        let diagnostic = "Bad request.\nCould not find service \"com.local.smartdownloads\" in domain for user gui: 501\n"
        let result = try OfflineDownloadsCutoverSystemAudit.runCommand(
            "/bin/sh", ["-c", "printf '%s' \"$1\" >&2; exit 113", "fixture", diagnostic],
            "synthetic stderr fixture")
        XCTAssertEqual(result.terminationStatus, 113)
        XCTAssertEqual(result.output, diagnostic)
        let (runner, _) = syntheticAuditRunner(
            userID: 501, currentPID: getpid(),
            legacyServiceStatus: result.terminationStatus, legacyServiceOutput: result.output)
        XCTAssertNoThrow(try OfflineDownloadsCutoverSystemAudit.verify(
            legacyStore: URL(fileURLWithPath: "/synthetic/legacy/Data"),
            userID: 501, currentPID: getpid(), commandRunner: runner))
    }

    func testLoginItemStatusesMapToExplicitAssessmentStates() throws {
        XCTAssertEqual(
            OfflineDownloadsCutoverGate.assessLoginItem(status: .notRegistered),
            .notRegistered
        )
        XCTAssertEqual(
            OfflineDownloadsCutoverGate.assessLoginItem(status: .enabled),
            .restartPossible
        )
        XCTAssertEqual(
            OfflineDownloadsCutoverGate.assessLoginItem(status: .requiresApproval),
            .restartPossible
        )
        XCTAssertEqual(
            OfflineDownloadsCutoverGate.assessLoginItem(status: .notFound),
            .indeterminate(.notFound)
        )
    }

    func testUnknownAndUnreadableLoginItemStatusesRemainIndeterminate() throws {
        let unknown = try XCTUnwrap(SMAppService.Status(rawValue: 999))
        XCTAssertEqual(
            OfflineDownloadsCutoverGate.assessLoginItem(status: unknown),
            .indeterminate(.unknownStatus(999))
        )

        enum ReadFailure: LocalizedError {
            case unavailable
            var errorDescription: String? { "synthetic status read failure" }
        }
        XCTAssertEqual(
            OfflineDownloadsCutoverGate.assessLoginItem(reading: { throw ReadFailure.unavailable }),
            .indeterminate(.readError("synthetic status read failure"))
        )
    }

    func testConfirmedNotRegisteredContinuesAndOtherUnprovenStatusesFailClosed() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-login-assessment")
        let setup = try makeSetup(in: fixture)
        var validationReached = false
        var operationReached = false
        let gate = OfflineDownloadsCutoverGate(
            instanceLease: setup.lease,
            operationLockURL: setup.operationLock,
            phase: .prepare,
            operatorConfirmed: true,
            preparedBootSession: nil,
            currentBootSession: "boot-1",
            launchAgentDirectories: [setup.launchAgents],
            loginItemAssessment: .notRegistered,
            verifyIndependentSystemState: {},
            validateBeforeMigration: { validationReached = true }
        )
        try gate.withQuiescentDownloads { operationReached = true }
        XCTAssertTrue(validationReached)
        XCTAssertTrue(operationReached)

        enum ReadFailure: LocalizedError {
            case unavailable
            var errorDescription: String? { "synthetic status read failure" }
        }
        let unknown = try XCTUnwrap(SMAppService.Status(rawValue: 999))
        let assessments: [(OfflineDownloadsCutoverGate.LoginItemAssessment, OfflineDownloadsCutoverGate.Failure)] = [
            (
                OfflineDownloadsCutoverGate.assessLoginItem(status: .enabled),
                .knownRestartSource("SMAppService.mainApp")
            ),
            (
                OfflineDownloadsCutoverGate.assessLoginItem(status: .requiresApproval),
                .knownRestartSource("SMAppService.mainApp")
            ),
            (
                OfflineDownloadsCutoverGate.assessLoginItem(status: unknown),
                .unsafeRestartSource("SMAppService.mainApp: неизвестный статус 999")
            ),
            (
                OfflineDownloadsCutoverGate.assessLoginItem(reading: { throw ReadFailure.unavailable }),
                .unsafeRestartSource("SMAppService.mainApp: ошибка чтения статуса: synthetic status read failure")
            )
        ]
        for (assessment, expectedFailure) in assessments {
            let verifySystemState: () throws -> Void = {
                if case .indeterminate(.notFound) = assessment {
                    throw OfflineDownloadsCutoverGate.Failure.unsafeRestartSource(
                        "synthetic independent system audit unavailable"
                    )
                }
            }
            let blockedGate = OfflineDownloadsCutoverGate(
                instanceLease: setup.lease,
                operationLockURL: setup.operationLock,
                phase: .prepare,
                operatorConfirmed: true,
                preparedBootSession: nil,
                currentBootSession: "boot-1",
                launchAgentDirectories: [setup.launchAgents],
                loginItemAssessment: assessment,
                verifyIndependentSystemState: verifySystemState,
                validateBeforeMigration: { XCTFail("Blocked state reached validation") }
            )
            XCTAssertThrowsError(try blockedGate.withQuiescentDownloads {
                XCTFail("Blocked state reached migration closure")
            }) {
                XCTAssertEqual($0 as? OfflineDownloadsCutoverGate.Failure, expectedFailure)
            }
        }
    }

    func testNotFoundContinuesOnlyWithCompleteIndependentSystemEvidence() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-notfound-audit")
        let setup = try makeSetup(in: fixture)
        let assessment = OfflineDownloadsCutoverGate.LoginItemAssessment.indeterminate(.notFound)
        let userID = getuid()
        let currentPID = getpid()
        let (runner, calls) = syntheticAuditRunner(userID: userID, currentPID: currentPID)
        let audit = {
            try OfflineDownloadsCutoverSystemAudit.verify(
                legacyStore: setup.roots.legacy,
                userID: userID,
                currentPID: currentPID,
                commandRunner: runner
            )
        }
        var operationReached = false
        let gate = OfflineDownloadsCutoverGate(
            instanceLease: setup.lease,
            operationLockURL: setup.operationLock,
            phase: .prepare,
            operatorConfirmed: true,
            preparedBootSession: nil,
            currentBootSession: "boot-1",
            launchAgentDirectories: [setup.launchAgents],
            loginItemAssessment: assessment,
            verifyIndependentSystemState: audit,
            validateBeforeMigration: {}
        )
        try gate.withQuiescentDownloads { operationReached = true }
        XCTAssertTrue(operationReached)
        XCTAssertEqual(Set(calls()), Set([
            "/usr/bin/sfltool dumpbtm",
            "/bin/launchctl print gui/\(userID)",
            "/bin/launchctl print system",
            "/bin/launchctl print-disabled gui/\(userID)",
            "/bin/launchctl print gui/\(userID)/\(OfflineDownloadsCutoverSystemAudit.legacySorterLabel)",
            "/bin/ps -ww -axo pid=,comm=",
            "/bin/ps -ww -axo pid=,command="
        ]))

        let blockedGate = OfflineDownloadsCutoverGate(
            instanceLease: setup.lease,
            operationLockURL: setup.operationLock,
            phase: .prepare,
            operatorConfirmed: true,
            preparedBootSession: nil,
            currentBootSession: "boot-1",
            launchAgentDirectories: [setup.launchAgents],
            loginItemAssessment: assessment,
            verifyIndependentSystemState: {
                throw OfflineDownloadsCutoverGate.Failure.unsafeRestartSource("BTM check unavailable")
            },
            validateBeforeMigration: { XCTFail("Unavailable audit reached validation") }
        )
        XCTAssertThrowsError(try blockedGate.withQuiescentDownloads {
            XCTFail("Unavailable audit reached migration")
        }) {
            XCTAssertEqual($0 as? OfflineDownloadsCutoverGate.Failure, .unsafeRestartSource("BTM check unavailable"))
        }
    }

    func testLegacySorterDisabledAndNotLoadedIsRequiredForCleanAudit() throws {
        let pid = getpid()
        let userID = getuid()
        let cases: [(String, String, String, Int32, String, String?)] = [
            ("enabled status", "\"com.local.smartdownloads\" => enabled", "Could not find service \"com.local.smartdownloads\" in domain for user gui: \(userID)", 113, "", nil),
            ("service loaded", "\"com.local.smartdownloads\" => disabled", "service state = running", 0, "", nil),
            ("label missing", "\"com.other.service\" => disabled", "Could not find service \"com.local.smartdownloads\" in domain for user gui: \(userID)", 113, "", nil),
            ("unknown disabled value", "\"com.local.smartdownloads\" => maybe", "Could not find service \"com.local.smartdownloads\" in domain for user gui: \(userID)", 113, "", nil),
            ("state command failed", "\"com.local.smartdownloads\" => disabled", "Could not find service \"com.local.smartdownloads\" in domain for user gui: \(userID)", 113, "", "print-disabled"),
            ("unexpected service code", "\"com.local.smartdownloads\" => disabled", "Could not find service \"com.local.smartdownloads\" in domain for user gui: \(userID)", 5, "", nil),
            ("unexpected service diagnostic", "\"com.local.smartdownloads\" => disabled", "Not registered", 113, "", nil),
            ("malformed disabled output", "\"com.local.smartdownloads\" => disabled", "Could not find service \"com.local.smartdownloads\" in domain for user gui: \(userID)", 113, "disabled services = {\n \"com.local.smartdownloads\" => disabled", nil),
            ("old Engine running", "\"com.local.smartdownloads\" => disabled", "Could not find service \"com.local.smartdownloads\" in domain for user gui: \(userID)", 113,
             "\(pid) /Applications/SiloWell.app/Contents/MacOS/SiloWell --diagnose\n451 /usr/bin/python3 /Applications/.Tactra.app/Contents/Resources/Engine/sort.py --apply", nil),
            ("label loaded in gui dump", "\"com.local.smartdownloads\" => disabled", "Could not find service \"com.local.smartdownloads\" in domain for user gui: \(userID)", 113,
             "\(pid) /Applications/SiloWell.app/Contents/MacOS/SiloWell --diagnose", nil)
        ]

        for (name, stateLine, serviceOutput, serviceStatus, processOutput, failingCommand) in cases {
            let guiOutput: String? = name == "label loaded in gui dump"
                ? "gui domain = {\n  service = com.local.smartdownloads\n}\ndisabled services = {\n  \"com.local.smartdownloads\" => disabled\n}"
                : nil
            let (runner, _) = syntheticAuditRunner(
                userID: userID,
                currentPID: pid,
                guiLaunchdOutput: guiOutput,
                disabledServicesOutput: "disabled services = {\n  \(stateLine)\n}",
                legacyServiceStatus: serviceStatus,
                legacyServiceOutput: serviceOutput,
                processOutput: processOutput.isEmpty ? nil : processOutput,
                failingCommand: failingCommand
            )
            XCTAssertThrowsError(try OfflineDownloadsCutoverSystemAudit.verify(
                legacyStore: URL(fileURLWithPath: "/synthetic/legacy/Data"),
                userID: userID,
                currentPID: pid,
                commandRunner: runner
            ), name) { error in
                XCTAssertTrue(error is OfflineDownloadsCutoverGate.Failure, name)
            }
        }

        let (emptyStateRunner, _) = syntheticAuditRunner(
            userID: userID, currentPID: pid, disabledServicesOutput: ""
        )
        XCTAssertThrowsError(try OfflineDownloadsCutoverSystemAudit.verify(
            legacyStore: URL(fileURLWithPath: "/synthetic/legacy/Data"),
            userID: userID,
            currentPID: pid,
            commandRunner: emptyStateRunner
        ))
    }

    func testOfflineGateStillRejectsActiveLoginItemWithDisabledLegacySorter() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-active-login")
        let setup = try makeSetup(in: fixture)
        let gate = OfflineDownloadsCutoverGate(
            instanceLease: setup.lease,
            operationLockURL: setup.operationLock,
            phase: .prepare,
            operatorConfirmed: true,
            preparedBootSession: nil,
            currentBootSession: "boot-1",
            launchAgentDirectories: [setup.launchAgents],
            loginItemAssessment: .restartPossible,
            verifyIndependentSystemState: { XCTFail("Audit ran despite active Login Item") },
            validateBeforeMigration: { XCTFail("Active Login Item reached validation") }
        )
        XCTAssertThrowsError(try gate.withQuiescentDownloads {}) {
            XCTAssertEqual($0 as? OfflineDownloadsCutoverGate.Failure, .knownRestartSource("SMAppService.mainApp"))
        }
    }

    func testBTMAndPlistChecksRecognizeTheHistoricalSorterLabel() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "offline-cutover-legacy-label")
        let setup = try makeSetup(in: fixture)
        let (btmRunner, _) = syntheticAuditRunner(
            userID: getuid(), currentPID: getpid(), btmOutput: "BTM entry: com.local.smartdownloads"
        )
        XCTAssertThrowsError(try OfflineDownloadsCutoverSystemAudit.verify(
            legacyStore: setup.roots.legacy,
            commandRunner: btmRunner
        ))

        let plist = setup.launchAgents.appendingPathComponent("legacy.plist")
        let contents: [String: Any] = [
            "Label": OfflineDownloadsCutoverSystemAudit.legacySorterLabel,
            "ProgramArguments": ["/usr/bin/python3", "/old/Engine/sort.py"]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0)
        try data.write(to: plist)
        XCTAssertEqual(try OfflineDownloadsCutoverGate.launchAgentConflicts(in: [setup.launchAgents]), [plist.path])
    }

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
        XCTAssertThrowsError(try loginItemSetup.coordinator(boot: "boot-1", loginItemAssessment: .restartPossible).prepare()) {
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

    private enum SyntheticAuditError: LocalizedError {
        case commandUnavailable
        var errorDescription: String? { "synthetic diagnostic command unavailable" }
    }

    private func syntheticAuditRunner(
        userID: uid_t,
        currentPID: pid_t,
        btmOutput: String = "BTM snapshot: no matching records",
        guiLaunchdOutput: String? = nil,
        systemLaunchdOutput: String = "system domain: no matching services",
        disabledServicesOutput: String? = nil,
        legacyServiceStatus: Int32 = 113,
        legacyServiceOutput: String? = nil,
        processOutput: String? = nil,
        processExecutableOutput: String? = nil,
        failingCommand: String? = nil
    ) -> (OfflineDownloadsCutoverSystemAudit.CommandRunner, () -> [String]) {
        let guiTarget = "gui/\(userID)"
        let disabledOutput = disabledServicesOutput ?? "disabled services = {\n  \"com.local.smartdownloads\" => disabled\n}"
        let guiOutput = guiLaunchdOutput ?? "gui domain = {\n}\n\(disabledOutput)"
        let processes = processOutput ?? "\(currentPID) /Applications/SiloWell.app/Contents/MacOS/SiloWell --maintenance"
        let executables = processExecutableOutput ?? processes.split(whereSeparator: \.isNewline).map { line in
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            return fields.count == 2 ? "\(fields[0]) \(fields[1].split(whereSeparator: \.isWhitespace).first ?? "")" : String(line)
        }.joined(separator: "\n")
        var calls: [String] = []

        let runner: OfflineDownloadsCutoverSystemAudit.CommandRunner = { executable, arguments, _ in
            calls.append("\(executable) \(arguments.joined(separator: " "))")
            if let failingCommand, arguments.contains(failingCommand) {
                throw SyntheticAuditError.commandUnavailable
            }
            if executable == "/usr/bin/sfltool", arguments == ["dumpbtm"] {
                return .init(terminationStatus: 0, output: btmOutput)
            }
            if executable == "/bin/launchctl", arguments == ["print", guiTarget] {
                return .init(terminationStatus: 0, output: guiOutput)
            }
            if executable == "/bin/launchctl", arguments == ["print", "system"] {
                return .init(terminationStatus: 0, output: systemLaunchdOutput)
            }
            if executable == "/bin/launchctl", arguments == ["print-disabled", guiTarget] {
                return .init(terminationStatus: 0, output: disabledOutput)
            }
            if executable == "/bin/launchctl",
               arguments == ["print", "\(guiTarget)/\(OfflineDownloadsCutoverSystemAudit.legacySorterLabel)"] {
                return .init(terminationStatus: legacyServiceStatus, output: legacyServiceOutput ?? "Could not find service \"com.local.smartdownloads\" in domain for user gui: \(userID)")
            }
            if executable == "/bin/ps", arguments == ["-ww", "-axo", "pid=,comm="] {
                return .init(terminationStatus: 0, output: executables)
            }
            if executable == "/bin/ps", arguments == ["-ww", "-axo", "pid=,command="] {
                return .init(terminationStatus: 0, output: processes)
            }
            throw SyntheticAuditError.commandUnavailable
        }
        return (runner, { calls })
    }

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
            loginItemAssessment: OfflineDownloadsCutoverGate.LoginItemAssessment = .notRegistered,
            verifyIndependentSystemState: @escaping () throws -> Void = {},
            undoStateIsTrusted: (() throws -> Bool)? = nil
        ) -> OfflineDownloadsCutoverCoordinator {
            // Test boot labels map to valid KERN_BOOTTIME tv_sec:tv_usec pairs.
            let hex = SHA256.hash(data: Data(boot.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
            let value = UInt64(hex, radix: 16)!
            let bootSession = "\(1_000_000_000 + value % 1_000_000_000):\((value / 1_000_000_000) % 1_000_000)"
            return OfflineDownloadsCutoverCoordinator(
                roots: roots, backupRoot: backup, preparationRecordURL: record,
                instanceLease: lease, operationLockURL: operationLock, migration: migration,
                operatorConfirmed: confirmed, currentBootSession: bootSession,
                launchAgentDirectories: [launchAgents], loginItemAssessment: loginItemAssessment,
                verifyIndependentSystemState: verifyIndependentSystemState,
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
