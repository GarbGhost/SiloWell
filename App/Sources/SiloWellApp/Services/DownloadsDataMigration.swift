import CryptoKit
import Darwin
import Foundation

/// A production implementation must hold the cross-version Downloads lock and
/// keep all Engine operations quiescent for the full duration of this closure.
/// App startup invokes it only from the controlled cutover route; the current
/// production gate still rejects before entering the migration closure.
protocol DownloadsDataMigrationSafetyGate {
    func withQuiescentDownloads<T>(_ operation: () throws -> T) throws -> T
}

struct DownloadsDataMigration {
    /// Only the offline coordinator may request cross-boot comparison after
    /// reading the protected preparation record and the current boot session.
    struct SourceComparison {
        fileprivate let permitsDeviceChange: Bool
        fileprivate let requiresExactDestinationTree: Bool
        static let strict = SourceComparison(permitsDeviceChange: false, requiresExactDestinationTree: false)

        private init(permitsDeviceChange: Bool, requiresExactDestinationTree: Bool) {
            self.permitsDeviceChange = permitsDeviceChange
            self.requiresExactDestinationTree = requiresExactDestinationTree
        }

        static func afterConfirmedReboot(preparedBootSession: String, currentBootSession: String) -> SourceComparison? {
            afterConfirmedReboot(
                preparedBootSession: preparedBootSession,
                currentBootSession: currentBootSession,
                requiresExactDestinationTree: true
            )
        }

        static func afterConfirmedRebootForOrdinaryLaunch(
            preparedBootSession: String, currentBootSession: String
        ) -> SourceComparison? {
            afterConfirmedReboot(
                preparedBootSession: preparedBootSession,
                currentBootSession: currentBootSession,
                requiresExactDestinationTree: false
            )
        }

        private static func afterConfirmedReboot(
            preparedBootSession: String,
            currentBootSession: String,
            requiresExactDestinationTree: Bool
        ) -> SourceComparison? {
            // OfflineDownloadsCutoverCommand.systemBootSession stores KERN_BOOTTIME
            // as "tv_sec:tv_usec", including in existing version-1 preparations.
            func bootTime(_ value: String) -> (Int64, Int64)? {
                let parts = value.split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count == 2,
                      parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy({ (48...57).contains($0) }) }),
                      let seconds = Int64(parts[0]), seconds > 0,
                      let micros = Int64(parts[1]), micros >= 0, micros < 1_000_000,
                      value == "\(seconds):\(micros)" else { return nil }
                return (seconds, micros)
            }
            guard let prepared = bootTime(preparedBootSession),
                  let current = bootTime(currentBootSession),
                  prepared != current else { return nil }
            return SourceComparison(permitsDeviceChange: true, requiresExactDestinationTree: requiresExactDestinationTree)
        }
    }

    enum Result: Equatable {
        case migrated(fileCount: Int, directoryCount: Int)
        case alreadyMigrated(fileCount: Int, directoryCount: Int)
    }

    enum StoreInspection: Equatable {
        case legacyAvailable
        case cleanInstall
        case interruptedMigration
        case completedMigration(Result)
    }

    enum MigrationError: Error, Equatable {
        case invalidRoot(String)
        case sourceMissing
        case destinationAlreadyExists
        case reservedName(String)
        case unsupportedFileType(String)
        case symbolicLink(String)
        case corruptJournal(String, Int)
        case sourceChanged(String)
        case stagingConflict(String)
        case destinationChanged(String)
        case legacySourceChangedAfterMigration(String)
        case invalidCompletionReceipt
        case invalidManifest
        case activeOperations
    }

    enum EntryKind: String, Codable { case directory, file }

    struct Entry: Codable, Equatable {
        let path: String
        let kind: EntryKind
        let byteCount: UInt64
        let sha256: String?
        let permissions: UInt16
        let modificationTime: TimeInterval
        let sourceDevice: UInt64
        let sourceInode: UInt64
        let sourceChangeTime: TimeInterval
        let sourceLinkCount: UInt64
    }

    private struct Manifest: Codable {
        let formatVersion: Int
        let state: String
        let sourceFingerprint: String
        let entries: [Entry]
    }

    /// Written only after the staged tree and complete manifest have been verified.
    /// It is published atomically with the directory and binds the manifest bytes.
    private struct CompletionReceipt: Codable {
        let formatVersion: Int
        let migrationID: String
        let sourceFingerprint: String
        let manifestSHA256: String
    }

    private struct FileIdentity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    private final class OwnedFD {
        let value: Int32
        init(_ value: Int32) { self.value = value }
        deinit { if value >= 0 { _ = close(value) } }
    }

    private final class DirectoryAnchor {
        let handle: OwnedFD
        let path: URL
        let identityChain: [FileIdentity]
        var fd: Int32 { handle.value }

        init(handle: OwnedFD, path: URL, identityChain: [FileIdentity]) {
            self.handle = handle
            self.path = path
            self.identityChain = identityChain
        }
    }

    static let manifestName = ".silowell-downloads-migration.json"
    static let completionReceiptName = ".silowell-downloads-migration-receipt.json"
    static let stagingDirectoryName = ".DownloadsAutomation.silowell-migration-staging"
    private static let mutableJournalPaths: Set<String> = ["sort_history.jsonl", "rename_history.jsonl"]
    private static let runtimeDirectoryPaths: Set<String> = [
        "Runtime",
        "Runtime/Tests",
        "Runtime/Tests/DownloadsSandbox",
        "Runtime/Tests/DownloadsSandbox/Downloads",
        "Runtime/Tests/DownloadsSandbox/Data",
        "Runtime/Tests/DownloadsSandbox/Temp"
    ]
    private static let runtimeDirectoriesWithMutableModificationTime: Set<String> = [
        "Runtime", "Runtime/Tests", "Runtime/Tests/DownloadsSandbox"
    ]
    private static let independentUndoLockDirectory = ".independent-undo-locks"
    private static let partialPrefix = ".silowell-partial-"
    private static let manifestTemporaryPrefix = ".silowell-manifest-tmp-"
    private static let validEvents: Set<String> = [
        "planned", "applied", "failed", "undo_planned", "undone", "undo_failed",
        "independent_planned", "independent_committed", "independent_aborted", "history_cleared"
    ]

    private let afterCopyingEntry: ((String) throws -> Void)?
    private let afterOpeningRoots: (() throws -> Void)?
    private let afterSourceInventory: (() throws -> Void)?
    private let beforePublication: (() throws -> Void)?

    /// Hooks inject deterministic races/failures in synthetic tests. Roots are always explicit.
    init(
        afterCopyingEntry: ((String) throws -> Void)? = nil,
        afterOpeningRoots: (() throws -> Void)? = nil,
        afterSourceInventory: (() throws -> Void)? = nil,
        beforePublication: (() throws -> Void)? = nil
    ) {
        self.afterCopyingEntry = afterCopyingEntry
        self.afterOpeningRoots = afterOpeningRoots
        self.afterSourceInventory = afterSourceInventory
        self.beforePublication = beforePublication
    }

    func migrate(
        from sourceRoot: URL,
        to destinationRoot: URL,
        using safetyGate: DownloadsDataMigrationSafetyGate
    ) throws -> Result {
        try safetyGate.withQuiescentDownloads {
            try migrateWhileQuiescent(from: sourceRoot, to: destinationRoot)
        }
    }

    /// Read-only startup inspection. Callers must hold the app instance lease and
    /// an exclusive Engine-operation lease while selecting a store. This never
    /// creates directories or treats an unreceipted destination as migrated.
    func inspectStore(
        from sourceRoot: URL, to destinationRoot: URL,
        sourceComparison: SourceComparison = .strict
    ) throws -> StoreInspection {
        let sourcePath = try validatedRoot(sourceRoot)
        let destinationPath = try standardizedAbsolute(destinationRoot)
        guard destinationPath.path != "/",
              sourcePath != destinationPath,
              !isAncestor(sourcePath, of: destinationPath),
              !isAncestor(destinationPath, of: sourcePath) else {
            throw MigrationError.invalidRoot(destinationPath.path)
        }

        let parentPath = destinationPath.deletingLastPathComponent().standardizedFileURL
        let destinationName = destinationPath.lastPathComponent
        guard validComponent(destinationName) else { throw MigrationError.invalidRoot(destinationPath.path) }
        let sourceAnchor = try openDirectoryAnchorIfPresent(sourcePath)
        guard let destinationParent = try openDirectoryAnchorIfPresent(parentPath) else {
            return sourceAnchor == nil ? .cleanInstall : .legacyAvailable
        }
        if let sourceAnchor { try verifyAnchor(sourceAnchor) }
        try verifyAnchor(destinationParent)

        if let kind = try itemKindIfPresent(named: destinationName, in: destinationParent.fd) {
            guard kind == .directory else { throw MigrationError.destinationAlreadyExists }
            let destination = try openDirectory(named: destinationName, in: destinationParent.fd)
            guard try itemKindIfPresent(named: Self.manifestName, in: destination.value) != nil else {
                // On a clean install (no legacy store present), SiloWell creates its own
                // DownloadsAutomation directory and journals without writing a migration manifest.
                guard sourceAnchor == nil else {
                    throw MigrationError.destinationAlreadyExists
                }
                return .cleanInstall
            }
            return .completedMigration(try verifyCommittedDestination(
                destination.value, sourceAnchor: sourceAnchor, sourceComparison: sourceComparison))
        }

        if try itemKindIfPresent(named: Self.stagingDirectoryName, in: destinationParent.fd) != nil {
            return .interruptedMigration
        }
        return sourceAnchor == nil ? .cleanInstall : .legacyAvailable
    }

    private func migrateWhileQuiescent(from sourceRoot: URL, to destinationRoot: URL) throws -> Result {
        let sourcePath = try validatedRoot(sourceRoot)
        let destinationPath = try standardizedAbsolute(destinationRoot)
        guard destinationPath.path != "/",
              sourcePath != destinationPath,
              !isAncestor(sourcePath, of: destinationPath),
              !isAncestor(destinationPath, of: sourcePath) else {
            throw MigrationError.invalidRoot(destinationPath.path)
        }

        let parentPath = destinationPath.deletingLastPathComponent().standardizedFileURL
        let destinationName = destinationPath.lastPathComponent
        guard validComponent(destinationName) else { throw MigrationError.invalidRoot(destinationPath.path) }
        let sourceAnchor = try openDirectoryAnchorIfPresent(sourcePath)
        let destinationParentExists = try openDirectoryAnchorIfPresent(parentPath) != nil
        guard sourceAnchor != nil || destinationParentExists else {
            throw MigrationError.sourceMissing
        }
        let destinationParent = try openDirectoryAnchor(parentPath, createMissing: sourceAnchor != nil)
        try afterOpeningRoots?()
        if let sourceAnchor { try verifyAnchor(sourceAnchor) }
        try verifyAnchor(destinationParent)

        if let destinationKind = try itemKindIfPresent(named: destinationName, in: destinationParent.fd) {
            guard destinationKind == .directory else { throw MigrationError.destinationAlreadyExists }
            let existing = try openDirectory(named: destinationName, in: destinationParent.fd)
            guard try itemKindIfPresent(named: Self.manifestName, in: existing.value) != nil else {
                throw MigrationError.destinationAlreadyExists
            }
            return try verifyCommittedDestination(existing.value, sourceAnchor: sourceAnchor)
        }

        guard let sourceAnchor else { throw MigrationError.sourceMissing }
        let sourceEntries = try inventory(at: sourceAnchor.fd, validatingJournals: true)
        guard !sourceEntries.contains(where: {
            $0.path == Self.manifestName
                || $0.path == Self.completionReceiptName
                || $0.path.split(separator: "/").contains(where: { $0.hasPrefix(Self.partialPrefix) })
        }) else {
            throw MigrationError.reservedName(Self.manifestName)
        }
        let fingerprint = try Self.fingerprint(sourceEntries)
        try afterSourceInventory?()
        try verifyAnchor(sourceAnchor)
        try verifyAnchor(destinationParent)

        let stageName = Self.stagingDirectoryName
        let stageFD: OwnedFD
        if try itemKindIfPresent(named: stageName, in: destinationParent.fd) == nil {
            guard mkdirat(destinationParent.fd, stageName, mode_t(0o700)) == 0 else {
                if errno == EEXIST { throw MigrationError.stagingConflict(stageName) }
                throw posixError()
            }
            try synchronizeDirectory(destinationParent.fd)
            stageFD = try openDirectory(named: stageName, in: destinationParent.fd)
            try writeManifest(
                Manifest(formatVersion: 1, state: "copying", sourceFingerprint: fingerprint, entries: sourceEntries),
                in: stageFD.value,
                replacing: false
            )
        } else {
            stageFD = try openDirectory(named: stageName, in: destinationParent.fd)
            let existingManifest = try readManifest(in: stageFD.value)
            guard existingManifest.formatVersion == 1,
                  existingManifest.sourceFingerprint == fingerprint,
                  existingManifest.entries == sourceEntries,
                  existingManifest.state == "copying" || existingManifest.state == "complete" else {
                throw MigrationError.stagingConflict(stageName)
            }
            if try itemKindIfPresent(named: Self.completionReceiptName, in: stageFD.value) != nil {
                let receipt = try readCompletionReceipt(in: stageFD.value, manifest: existingManifest)
                guard receipt.sourceFingerprint == fingerprint else {
                    throw MigrationError.invalidCompletionReceipt
                }
            }
            try verifyStagingContents(stageFD.value, entries: sourceEntries)
        }

        try copyEntries(sourceEntries, from: sourceAnchor.fd, to: stageFD.value)
        let currentSourceEntries = try inventory(at: sourceAnchor.fd, validatingJournals: true)
        guard try Self.fingerprint(currentSourceEntries) == fingerprint else {
            throw MigrationError.sourceChanged("source tree changed during migration")
        }
        try verifyTree(at: stageFD.value, expectedEntries: sourceEntries,
                       ignoredRootNames: [Self.manifestName, Self.completionReceiptName])
        try verifyAnchor(sourceAnchor)
        try verifyAnchor(destinationParent)

        try writeManifest(
            Manifest(formatVersion: 1, state: "complete", sourceFingerprint: fingerprint, entries: sourceEntries),
            in: stageFD.value,
            replacing: true
        )
        try synchronizeDirectory(stageFD.value)
        let completeManifest = try readManifest(in: stageFD.value)
        try writeCompletionReceipt(for: completeManifest, in: stageFD.value)
        try synchronizeDirectory(stageFD.value)
        try beforePublication?()
        try verifyAnchor(sourceAnchor)
        try verifyAnchor(destinationParent)
        try verifyNamedDirectory(stageName, in: destinationParent.fd, matches: stageFD.value)

        let publishResult = stageName.withCString { stageCString in
            destinationName.withCString { destinationCString in
                renameatx_np(destinationParent.fd, stageCString, destinationParent.fd, destinationCString, UInt32(RENAME_EXCL))
            }
        }
        guard publishResult == 0 else {
            if errno == EEXIST || errno == ENOTEMPTY { throw MigrationError.destinationAlreadyExists }
            throw posixError()
        }
        try synchronizeDirectory(destinationParent.fd)
        return .migrated(
            fileCount: sourceEntries.filter { $0.kind == .file }.count,
            directoryCount: sourceEntries.filter { $0.kind == .directory }.count
        )
    }

    private func verifyCommittedDestination(
        _ destinationFD: Int32, sourceAnchor: DirectoryAnchor?,
        sourceComparison: SourceComparison = .strict
    ) throws -> Result {
        let manifest = try readManifest(in: destinationFD)
        guard manifest.formatVersion == 1, manifest.state == "complete" else {
            throw MigrationError.invalidManifest
        }
        guard try Self.fingerprint(manifest.entries) == manifest.sourceFingerprint else {
            throw MigrationError.invalidManifest
        }
        let receipt = try readCompletionReceipt(in: destinationFD, manifest: manifest)
        if sourceComparison.permitsDeviceChange, sourceAnchor == nil { throw MigrationError.sourceMissing }
        var currentSnapshot: [Entry]?
        if let sourceAnchor {
            let currentSourceEntries = try inventory(at: sourceAnchor.fd, validatingJournals: true)
            let matches: Bool
            if sourceComparison.permitsDeviceChange {
                matches = Self.sourceEntriesMatch(manifest.entries, currentSourceEntries, comparison: sourceComparison)
            } else {
                matches = try Self.fingerprint(currentSourceEntries) == receipt.sourceFingerprint
            }
            guard matches else {
                throw MigrationError.legacySourceChangedAfterMigration("source tree changed after migration")
            }
            currentSnapshot = currentSourceEntries
            try afterSourceInventory?()
            try verifyAnchor(sourceAnchor)
        }
        try verifyEvolvedDestination(at: destinationFD, manifestEntries: manifest.entries)
        if sourceComparison.requiresExactDestinationTree {
            // This scoped mode verifies a prepared backup, not a mutable live store.
            try verifyTree(at: destinationFD, expectedEntries: manifest.entries,
                           ignoredRootNames: [Self.manifestName, Self.completionReceiptName])
        }
        if let sourceAnchor, let currentSnapshot {
            // This is a same-operation comparison, never a cross-boot one.
            // Include current device/inode and every other inventory field.
            let finalSourceEntries = try inventory(at: sourceAnchor.fd, validatingJournals: true)
            guard try Self.fingerprint(finalSourceEntries) == Self.fingerprint(currentSnapshot) else {
                throw MigrationError.sourceChanged("source tree changed during verification")
            }
            try verifyAnchor(sourceAnchor)
        }
        return .alreadyMigrated(
            fileCount: manifest.entries.filter { $0.kind == .file }.count,
            directoryCount: manifest.entries.filter { $0.kind == .directory }.count
        )
    }

    static func sourceEntriesMatch(_ prepared: [Entry], _ current: [Entry], comparison: SourceComparison) -> Bool {
        guard prepared.count == current.count,
              Set(prepared.map(\.path)).count == prepared.count,
              Set(current.map(\.path)).count == current.count else { return false }
        let left = prepared.sorted { $0.path < $1.path }
        let right = current.sorted { $0.path < $1.path }
        return zip(left, right).allSatisfy { old, now in
            old.path == now.path && old.kind == now.kind && old.byteCount == now.byteCount
                && old.sha256 == now.sha256 && old.permissions == now.permissions
                && old.modificationTime == now.modificationTime && old.sourceInode == now.sourceInode
                && old.sourceChangeTime == now.sourceChangeTime && old.sourceLinkCount == now.sourceLinkCount
                && (comparison.permitsDeviceChange || old.sourceDevice == now.sourceDevice)
        }
    }

    /// The old store is immutable after cutover. The new store may append to its two
    /// root journals, create or remove confirmed empty per-operation lock files and
    /// their directory, and initialize the isolated Runtime directory tree. Other
    /// destination changes remain conflicts.
    private func verifyEvolvedDestination(at rootFD: Int32, manifestEntries: [Entry]) throws {
        let ignoredMetadata: Set<String> = [Self.manifestName, Self.completionReceiptName]
        let actualEntries = try inventory(at: rootFD, validatingJournals: true)
            .filter { !ignoredMetadata.contains($0.path) }
        let expected = Dictionary(uniqueKeysWithValues: manifestEntries.map { ($0.path, $0) })
        let actual = Dictionary(uniqueKeysWithValues: actualEntries.map { ($0.path, $0) })
        for path in Set(expected.keys).union(actual.keys) {
            let oldEntry = expected[path]
            let newEntry = actual[path]
            if Self.mutableJournalPaths.contains(path) {
                guard let newEntry, newEntry.kind == .file,
                      oldEntry == nil || oldEntry?.kind == .file else {
                    throw MigrationError.destinationChanged(path)
                }
                guard newEntry.permissions & 0o022 == 0,
                      oldEntry == nil || oldEntry?.permissions == newEntry.permissions else {
                    throw MigrationError.destinationChanged(path)
                }
                continue
            }

            if Self.runtimeDirectoryPaths.contains(path) {
                guard let newEntry, newEntry.kind == .directory,
                      newEntry.permissions & 0o022 == 0 else {
                    throw MigrationError.destinationChanged(path)
                }
                if let oldEntry {
                    guard oldEntry.kind == .directory,
                          oldEntry.permissions == newEntry.permissions,
                          Self.runtimeDirectoriesWithMutableModificationTime.contains(path)
                            || timestampsMatch(oldEntry.modificationTime, newEntry.modificationTime) else {
                        throw MigrationError.destinationChanged(path)
                    }
                }
                continue
            }

            if path == Self.independentUndoLockDirectory {
                if newEntry == nil {
                    guard let oldEntry, oldEntry.kind == .directory,
                          oldEntry.permissions & 0o022 == 0 else {
                        throw MigrationError.destinationChanged(path)
                    }
                    // The Engine creates this directory on demand. Its removal is
                    // safe only when every manifest child also passes the narrow
                    // empty-lock-file rule below; unknown children still conflict.
                    continue
                }
                guard let newEntry, newEntry.kind == .directory,
                      newEntry.permissions & 0o022 == 0,
                      oldEntry == nil || oldEntry?.kind == .directory,
                      oldEntry == nil || oldEntry?.permissions == newEntry.permissions else {
                    throw MigrationError.destinationChanged(path)
                }
                continue
            }

            if path.hasPrefix(Self.independentUndoLockDirectory + "/") {
                guard Self.isIndependentUndoLockFile(path) else {
                    throw MigrationError.destinationChanged(path)
                }
                if newEntry == nil {
                    guard let oldEntry, oldEntry.kind == .file, oldEntry.byteCount == 0,
                          oldEntry.permissions & 0o077 == 0 else {
                        throw MigrationError.destinationChanged(path)
                    }
                    continue
                }
                guard let newEntry, newEntry.kind == .file, newEntry.byteCount == 0,
                      newEntry.permissions & 0o077 == 0 else {
                    throw MigrationError.destinationChanged(path)
                }
                if let oldEntry {
                    guard oldEntry.kind == .file, treesMatch([oldEntry], [newEntry]) else {
                        throw MigrationError.destinationChanged(path)
                    }
                }
                continue
            }

            guard let oldEntry, let newEntry else { throw MigrationError.destinationChanged(path) }
            if oldEntry.kind == .directory {
                guard newEntry.kind == .directory,
                      oldEntry.permissions == newEntry.permissions,
                      timestampsMatch(oldEntry.modificationTime, newEntry.modificationTime) else {
                    throw MigrationError.destinationChanged(path)
                }
            } else if !treesMatch([oldEntry], [newEntry]) {
                throw MigrationError.destinationChanged(path)
            }
        }
    }

    private static func isIndependentUndoLockFile(_ path: String) -> Bool {
        path.range(
            of: #"^\.independent-undo-locks/[0-9a-f]{32}\.lock$"#,
            options: .regularExpression
        ) != nil
    }

    private func copyEntries(_ entries: [Entry], from sourceFD: Int32, to stageFD: Int32) throws {
        let directories = entries.filter { $0.kind == .directory }
        for entry in directories { try ensureDirectory(entry.path, under: stageFD) }

        for entry in entries where entry.kind == .file {
            let (sourceParent, sourceName) = try openParent(for: entry.path, under: sourceFD)
            let sourceFile = try openRegularFile(named: sourceName, in: sourceParent.value, relativePath: entry.path)
            var before = stat()
            guard fstat(sourceFile.value, &before) == 0, sourceMatches(entry, stat: before) else {
                throw MigrationError.sourceChanged(entry.path)
            }

            let (targetParent, targetName) = try openParent(for: entry.path, under: stageFD)
            if let kind = try itemKindIfPresent(named: targetName, in: targetParent.value) {
                guard kind == .file, try matches(entry, named: targetName, in: targetParent.value) else {
                    throw MigrationError.stagingConflict(entry.path)
                }
                continue
            }

            let partialName = Self.partialPrefix + Self.sha256(Data(entry.path.utf8)) + ".tmp"
            if let partialKind = try itemKindIfPresent(named: partialName, in: targetParent.value) {
                guard partialKind == .file else { throw MigrationError.stagingConflict(partialName) }
                guard unlinkat(targetParent.value, partialName, 0) == 0 else { throw posixError() }
            }
            let partialFD = partialName.withCString {
                openat(targetParent.value, $0, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            }
            guard partialFD >= 0 else {
                if errno == EEXIST { throw MigrationError.stagingConflict(partialName) }
                throw posixError()
            }
            let output = OwnedFD(partialFD)
            let copiedDigest = try copyAndHash(from: sourceFile.value, to: output.value)
            var after = stat()
            guard fstat(sourceFile.value, &after) == 0,
                  sourceMatches(entry, stat: after),
                  copiedDigest == entry.sha256 else {
                throw MigrationError.sourceChanged(entry.path)
            }
            try applyMetadata(entry, to: output.value)
            guard try matches(entry, fd: output.value) else { throw MigrationError.stagingConflict(entry.path) }
            try synchronizeFile(output.value)

            let result = partialName.withCString { partialCString in
                targetName.withCString { targetCString in
                    renameatx_np(targetParent.value, partialCString, targetParent.value, targetCString, UInt32(RENAME_EXCL))
                }
            }
            guard result == 0 else {
                if errno == EEXIST || errno == ENOTEMPTY { throw MigrationError.stagingConflict(entry.path) }
                throw posixError()
            }
            try synchronizeDirectory(targetParent.value)
            try afterCopyingEntry?(entry.path)
        }

        for entry in directories.sorted(by: {
            $0.path.split(separator: "/").count > $1.path.split(separator: "/").count
        }) {
            let directory = try openDirectory(entry.path, under: stageFD)
            try applyMetadata(entry, to: directory.value)
            try synchronizeDirectory(directory.value)
        }
    }

    private func inventory(at rootFD: Int32, validatingJournals: Bool) throws -> [Entry] {
        var entries: [Entry] = []
        try appendEntries(in: rootFD, parentPath: "", into: &entries, validatingJournals: validatingJournals)
        return entries.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func appendEntries(
        in directoryFD: Int32,
        parentPath: String,
        into entries: inout [Entry],
        validatingJournals: Bool
    ) throws {
        for name in try directoryEntries(directoryFD) {
            guard validComponent(name) else { throw MigrationError.invalidRoot(name) }
            let relative = parentPath.isEmpty ? name : "\(parentPath)/\(name)"
            var pathStat = stat()
            guard fstatat(directoryFD, name, &pathStat, AT_SYMLINK_NOFOLLOW) == 0 else { throw posixError() }
            switch modeType(pathStat.st_mode) {
            case .directory:
                let child = try openDirectory(named: name, in: directoryFD)
                var opened = stat()
                guard fstat(child.value, &opened) == 0, sameObject(pathStat, opened) else {
                    throw MigrationError.sourceChanged(relative)
                }
                entries.append(makeEntry(path: relative, kind: .directory, stat: opened, byteCount: 0, digest: nil))
                try appendEntries(in: child.value, parentPath: relative, into: &entries, validatingJournals: validatingJournals)
            case .file:
                let file = try openRegularFile(named: name, in: directoryFD, relativePath: relative)
                var opened = stat()
                guard fstat(file.value, &opened) == 0, sameObject(pathStat, opened) else {
                    throw MigrationError.sourceChanged(relative)
                }
                let size = UInt64(opened.st_size)
                let digest = try sha256(fd: file.value, size: size)
                var final = stat()
                guard fstat(file.value, &final) == 0, stableSnapshot(opened, final) else {
                    throw MigrationError.sourceChanged(relative)
                }
                entries.append(makeEntry(path: relative, kind: .file, stat: final, byteCount: size, digest: digest))
                if validatingJournals && URL(fileURLWithPath: name).pathExtension.lowercased() == "jsonl" {
                    let bytes = try readData(fd: file.value, size: size)
                    try validateJSONLines(bytes, relativePath: relative, fileName: name)
                }
            case .symbolicLink:
                throw MigrationError.symbolicLink(relative)
            case .other:
                throw MigrationError.unsupportedFileType(relative)
            }
        }
    }

    private func validateJSONLines(_ data: Data, relativePath: String, fileName: String) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            throw MigrationError.corruptJournal(relativePath, 1)
        }
        let knownJournal = ["sort_history.jsonl", "rename_history.jsonl"].contains(fileName)
        for (index, line) in text.components(separatedBy: .newlines).enumerated() {
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let lineData = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: lineData),
                  let record = object as? [String: Any] else {
                throw MigrationError.corruptJournal(relativePath, index + 1)
            }
            guard knownJournal else { continue }
            guard let id = record["id"] as? String, !id.isEmpty,
                  let event = record["event"] as? String, Self.validEvents.contains(event),
                  record["timestamp"] is String,
                  record["error"] == nil || record["error"] is String else {
                throw MigrationError.corruptJournal(relativePath, index + 1)
            }
            if event == "planned" {
                guard let oldName = record["old_name"] as? String, !oldName.isEmpty,
                      let newName = record["new_name"] as? String, !newName.isEmpty,
                      let digest = record["sha256"] as? String,
                      digest.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil else {
                    throw MigrationError.corruptJournal(relativePath, index + 1)
                }
            }
        }
    }

    private func verifyStagingContents(_ stageFD: Int32, entries: [Entry]) throws {
        let expected = Set(entries.map(\.path))
        let partialNames = Set(entries.filter { $0.kind == .file }.map {
            Self.partialPrefix + Self.sha256(Data($0.path.utf8)) + ".tmp"
        })
        var actual = Set<String>()
        try collectRelativePaths(in: stageFD, parentPath: "", into: &actual)
        actual.remove(Self.manifestName)
        actual.remove(Self.completionReceiptName)
        for path in actual where !expected.contains(path) {
            let parts = path.split(separator: "/").map(String.init)
            guard let name = parts.last, partialNames.contains(name) else {
                throw MigrationError.stagingConflict(path)
            }
            let parent = try openDirectory(parts.dropLast().joined(separator: "/"), under: stageFD)
            guard try itemKindIfPresent(named: name, in: parent.value) == .file else {
                throw MigrationError.stagingConflict(path)
            }
        }
        for entry in entries {
            if try itemKindIfPresent(at: entry.path, under: stageFD) != nil,
               try entryKind(at: entry.path, under: stageFD) != entry.kind {
                throw MigrationError.stagingConflict(entry.path)
            }
        }
    }

    private func verifyTree(at rootFD: Int32, expectedEntries: [Entry], ignoredRootNames: Set<String>) throws {
        let actual = try inventory(at: rootFD, validatingJournals: false)
            .filter { !ignoredRootNames.contains($0.path) }
        guard treesMatch(expectedEntries, actual) else {
            throw MigrationError.destinationChanged(firstMismatch(expectedEntries, actual))
        }
    }

    private func treesMatch(_ expected: [Entry], _ actual: [Entry]) -> Bool {
        guard expected.count == actual.count else { return false }
        return zip(expected, actual).allSatisfy { lhs, rhs in
            lhs.path == rhs.path
                && lhs.kind == rhs.kind
                && lhs.byteCount == rhs.byteCount
                && lhs.sha256 == rhs.sha256
                && lhs.permissions == rhs.permissions
                && timestampsMatch(lhs.modificationTime, rhs.modificationTime)
        }
    }

    private func collectRelativePaths(in directoryFD: Int32, parentPath: String, into paths: inout Set<String>) throws {
        for name in try directoryEntries(directoryFD) {
            let path = parentPath.isEmpty ? name : "\(parentPath)/\(name)"
            paths.insert(path)
            if try itemKindIfPresent(named: name, in: directoryFD) == .directory {
                let child = try openDirectory(named: name, in: directoryFD)
                try collectRelativePaths(in: child.value, parentPath: path, into: &paths)
            }
        }
    }

    private func firstMismatch(_ expected: [Entry], _ actual: [Entry]) -> String {
        let left = Dictionary(uniqueKeysWithValues: expected.map { ($0.path, $0) })
        let right = Dictionary(uniqueKeysWithValues: actual.map { ($0.path, $0) })
        for path in Set(left.keys).union(right.keys).sorted() where left[path] != right[path] { return path }
        return "<unknown>"
    }

    private func matches(_ entry: Entry, named name: String, in parentFD: Int32) throws -> Bool {
        let file = try openRegularFile(named: name, in: parentFD, relativePath: entry.path)
        return try matches(entry, fd: file.value)
    }

    private func matches(_ entry: Entry, fd: Int32) throws -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0,
              modeType(info.st_mode) == (entry.kind == .file ? .file : .directory),
              UInt16(info.st_mode & mode_t(0o7777)) == entry.permissions,
              timestampsMatch(modificationTime(info), entry.modificationTime) else { return false }
        if entry.kind == .directory { return true }
        guard UInt64(info.st_size) == entry.byteCount else { return false }
        return try sha256(fd: fd, size: entry.byteCount) == entry.sha256
    }

    private func applyMetadata(_ entry: Entry, to fd: Int32) throws {
        guard fchmod(fd, mode_t(entry.permissions)) == 0 else { throw posixError() }
        let seconds = floor(entry.modificationTime)
        let micros = Int32(((entry.modificationTime - seconds) * 1_000_000).rounded())
        let times = [
            timeval(tv_sec: Int(seconds), tv_usec: micros),
            timeval(tv_sec: Int(seconds), tv_usec: micros)
        ]
        guard times.withUnsafeBufferPointer({ futimes(fd, $0.baseAddress) }) == 0 else { throw posixError() }
    }

    private func readManifest(in directoryFD: Int32) throws -> Manifest {
        do {
            let file = try openRegularFile(named: Self.manifestName, in: directoryFD, relativePath: Self.manifestName)
            var info = stat()
            guard fstat(file.value, &info) == 0, info.st_size >= 0 else { throw MigrationError.invalidManifest }
            return try JSONDecoder().decode(Manifest.self, from: readData(fd: file.value, size: UInt64(info.st_size)))
        } catch {
            throw MigrationError.invalidManifest
        }
    }

    private func readCompletionReceipt(in directoryFD: Int32, manifest: Manifest) throws -> CompletionReceipt {
        do {
            let file = try openRegularFile(
                named: Self.completionReceiptName,
                in: directoryFD,
                relativePath: Self.completionReceiptName
            )
            var info = stat()
            guard fstat(file.value, &info) == 0, info.st_size >= 0 else {
                throw MigrationError.invalidCompletionReceipt
            }
            let receipt = try JSONDecoder().decode(
                CompletionReceipt.self,
                from: readData(fd: file.value, size: UInt64(info.st_size))
            )
            guard receipt.formatVersion == 1,
                  UUID(uuidString: receipt.migrationID) != nil,
                  receipt.sourceFingerprint == manifest.sourceFingerprint,
                  receipt.manifestSHA256 == Self.sha256(try encodeManifest(manifest)) else {
                throw MigrationError.invalidCompletionReceipt
            }
            return receipt
        } catch let error as MigrationError {
            throw error
        } catch {
            throw MigrationError.invalidCompletionReceipt
        }
    }

    private func writeCompletionReceipt(for manifest: Manifest, in directoryFD: Int32) throws {
        if try itemKindIfPresent(named: Self.completionReceiptName, in: directoryFD) != nil {
            _ = try readCompletionReceipt(in: directoryFD, manifest: manifest)
            return
        }
        let receipt = CompletionReceipt(
            formatVersion: 1,
            migrationID: UUID().uuidString.lowercased(),
            sourceFingerprint: manifest.sourceFingerprint,
            manifestSHA256: Self.sha256(try encodeManifest(manifest))
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(receipt)
        let fd = Self.completionReceiptName.withCString {
            openat(directoryFD, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else {
            if errno == EEXIST {
                _ = try readCompletionReceipt(in: directoryFD, manifest: manifest)
                return
            }
            throw posixError()
        }
        let file = OwnedFD(fd)
        try writeAll(bytes, to: file.value)
        try synchronizeFile(file.value)
    }

    private func encodeManifest(_ manifest: Manifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(manifest)
    }

    private func writeManifest(_ manifest: Manifest, in directoryFD: Int32, replacing: Bool) throws {
        let bytes = try encodeManifest(manifest)
        let temporary = Self.manifestTemporaryPrefix + UUID().uuidString.lowercased()
        let fd = temporary.withCString {
            openat(directoryFD, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else { throw posixError() }
        let file = OwnedFD(fd)
        try writeAll(bytes, to: file.value)
        try synchronizeFile(file.value)
        let result = temporary.withCString { temporaryCString in
            Self.manifestName.withCString { manifestCString in
                replacing
                    ? renameat(directoryFD, temporaryCString, directoryFD, manifestCString)
                    : renameatx_np(directoryFD, temporaryCString, directoryFD, manifestCString, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else { throw posixError() }
        try synchronizeDirectory(directoryFD)
    }

    private func ensureDirectory(_ path: String, under rootFD: Int32) throws {
        var current = OwnedFD(dup(rootFD))
        guard current.value >= 0 else { throw posixError() }
        for component in try pathComponents(path) {
            if try itemKindIfPresent(named: component, in: current.value) == nil {
                let result = component.withCString { mkdirat(current.value, $0, mode_t(0o700)) }
                if result != 0 && errno != EEXIST { throw posixError() }
            }
            current = try openDirectory(named: component, in: current.value)
        }
    }

    private func openDirectory(_ path: String, under rootFD: Int32) throws -> OwnedFD {
        if path.isEmpty {
            let fd = dup(rootFD)
            guard fd >= 0 else { throw posixError() }
            return OwnedFD(fd)
        }
        var current = OwnedFD(dup(rootFD))
        guard current.value >= 0 else { throw posixError() }
        for component in try pathComponents(path) {
            current = try openDirectory(named: component, in: current.value)
        }
        return current
    }

    private func openDirectory(named name: String, in parentFD: Int32) throws -> OwnedFD {
        guard validComponent(name) else { throw MigrationError.invalidRoot(name) }
        if try itemKindIfPresent(named: name, in: parentFD) == .symbolicLink {
            throw MigrationError.symbolicLink(name)
        }
        let fd = name.withCString {
            openat(parentFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { throw posixError() }
        return OwnedFD(fd)
    }

    private func openRegularFile(named name: String, in parentFD: Int32, relativePath: String) throws -> OwnedFD {
        switch try itemKindIfPresent(named: name, in: parentFD) {
        case .symbolicLink: throw MigrationError.symbolicLink(relativePath)
        case .file: break
        case .directory, .other: throw MigrationError.unsupportedFileType(relativePath)
        case nil: throw MigrationError.sourceChanged(relativePath)
        }
        let fd = name.withCString { openat(parentFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else { throw posixError() }
        let file = OwnedFD(fd)
        var info = stat()
        guard fstat(fd, &info) == 0, modeType(info.st_mode) == .file else {
            throw MigrationError.sourceChanged(relativePath)
        }
        return file
    }

    private func openParent(for path: String, under rootFD: Int32) throws -> (OwnedFD, String) {
        let parts = try pathComponents(path)
        guard let name = parts.last else { throw MigrationError.invalidRoot(path) }
        return (try openDirectory(parts.dropLast().joined(separator: "/"), under: rootFD), name)
    }

    private func entryKind(at path: String, under rootFD: Int32) throws -> EntryKind {
        let (parent, name) = try openParent(for: path, under: rootFD)
        switch try itemKindIfPresent(named: name, in: parent.value) {
        case .directory: return .directory
        case .file: return .file
        case .symbolicLink: throw MigrationError.symbolicLink(path)
        case .other: throw MigrationError.unsupportedFileType(path)
        case nil: throw MigrationError.invalidRoot(path)
        }
    }

    private func itemKindIfPresent(at path: String, under rootFD: Int32) throws -> ItemKind? {
        let (parent, name) = try openParent(for: path, under: rootFD)
        return try itemKindIfPresent(named: name, in: parent.value)
    }

    private func itemKindIfPresent(named name: String, in parentFD: Int32) throws -> ItemKind? {
        var info = stat()
        let result = name.withCString { fstatat(parentFD, $0, &info, AT_SYMLINK_NOFOLLOW) }
        guard result == 0 else {
            if errno == ENOENT { return nil }
            throw posixError()
        }
        return modeType(info.st_mode)
    }

    private func verifyNamedDirectory(_ name: String, in parentFD: Int32, matches descriptorFD: Int32) throws {
        var descriptorStat = stat()
        var namedStat = stat()
        guard fstat(descriptorFD, &descriptorStat) == 0,
              name.withCString({ fstatat(parentFD, $0, &namedStat, AT_SYMLINK_NOFOLLOW) }) == 0,
              modeType(namedStat.st_mode) == .directory,
              sameObject(descriptorStat, namedStat) else {
            throw MigrationError.stagingConflict(name)
        }
    }

    private enum ItemKind: Equatable { case directory, file, symbolicLink, other }

    private func modeType(_ mode: mode_t) -> ItemKind {
        switch mode & mode_t(S_IFMT) {
        case mode_t(S_IFDIR): return .directory
        case mode_t(S_IFREG): return .file
        case mode_t(S_IFLNK): return .symbolicLink
        default: return .other
        }
    }

    private func directoryEntries(_ fd: Int32) throws -> [String] {
        let scanFD = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard scanFD >= 0 else { throw posixError() }
        guard let directory = fdopendir(scanFD) else {
            _ = close(scanFD)
            throw posixError()
        }
        defer { closedir(directory) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(validatingUTF8: $0)
                }
            }
            guard let name else { throw MigrationError.invalidRoot("filename is not valid UTF-8") }
            if name != "." && name != ".." { names.append(name) }
            errno = 0
        }
        if errno != 0 { throw posixError() }
        return names.sorted()
    }

    private func openDirectoryAnchor(_ url: URL, createMissing: Bool) throws -> DirectoryAnchor {
        let path = try standardizedAbsolute(url)
        var current = OwnedFD(open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
        guard current.value >= 0 else { throw posixError() }
        var identities: [FileIdentity] = []
        var rootStat = stat()
        guard fstat(current.value, &rootStat) == 0 else { throw posixError() }
        identities.append(identity(rootStat))

        for component in path.pathComponents.dropFirst() {
            guard validComponent(component) else { throw MigrationError.invalidRoot(path.path) }
            var before = stat()
            var result = component.withCString { fstatat(current.value, $0, &before, AT_SYMLINK_NOFOLLOW) }
            if result != 0 {
                guard errno == ENOENT, createMissing else { throw posixError() }
                let made = component.withCString { mkdirat(current.value, $0, mode_t(0o700)) }
                if made != 0 && errno != EEXIST { throw posixError() }
                if made == 0 { try synchronizeDirectory(current.value) }
                result = component.withCString { fstatat(current.value, $0, &before, AT_SYMLINK_NOFOLLOW) }
                guard result == 0 else { throw posixError() }
            }
            switch modeType(before.st_mode) {
            case .symbolicLink: throw MigrationError.symbolicLink(component)
            case .directory: break
            default: throw MigrationError.invalidRoot(path.path)
            }
            let childFD = component.withCString {
                openat(current.value, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard childFD >= 0 else { throw posixError() }
            let child = OwnedFD(childFD)
            var after = stat()
            guard fstat(childFD, &after) == 0, sameObject(before, after) else {
                throw MigrationError.sourceChanged(path.path)
            }
            identities.append(identity(after))
            current = child
        }
        return DirectoryAnchor(handle: current, path: path, identityChain: identities)
    }

    private func openDirectoryAnchorIfPresent(_ url: URL) throws -> DirectoryAnchor? {
        do {
            return try openDirectoryAnchor(url, createMissing: false)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == ENOENT {
            return nil
        }
    }

    private func verifyAnchor(_ anchor: DirectoryAnchor) throws {
        let current = try openDirectoryAnchor(anchor.path, createMissing: false)
        guard current.identityChain == anchor.identityChain else {
            throw MigrationError.sourceChanged(anchor.path.path)
        }
    }

    private func validatedRoot(_ url: URL) throws -> URL {
        let path = try standardizedAbsolute(url)
        guard path.path != "/" else { throw MigrationError.invalidRoot(path.path) }
        return path
    }

    private func standardizedAbsolute(_ url: URL) throws -> URL {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.pathComponents.contains("..") else {
            throw MigrationError.invalidRoot(url.path)
        }
        let standardized = url.standardizedFileURL
        guard standardized.path == url.path else { throw MigrationError.invalidRoot(url.path) }
        return standardized
    }

    private func pathComponents(_ path: String) throws -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.isEmpty, parts.allSatisfy(validComponent) else { throw MigrationError.invalidRoot(path) }
        return parts
    }

    private func validComponent(_ component: String) -> Bool {
        !component.isEmpty && component != "." && component != ".."
            && !component.contains("/") && !component.contains("\0")
    }

    private func makeEntry(path: String, kind: EntryKind, stat: stat, byteCount: UInt64, digest: String?) -> Entry {
        Entry(
            path: path,
            kind: kind,
            byteCount: byteCount,
            sha256: digest,
            permissions: UInt16(stat.st_mode & mode_t(0o7777)),
            modificationTime: modificationTime(stat),
            sourceDevice: UInt64(stat.st_dev),
            sourceInode: UInt64(stat.st_ino),
            sourceChangeTime: changeTime(stat),
            sourceLinkCount: UInt64(stat.st_nlink)
        )
    }

    private func sourceMatches(_ entry: Entry, stat: stat) -> Bool {
        UInt64(stat.st_dev) == entry.sourceDevice
            && UInt64(stat.st_ino) == entry.sourceInode
            && UInt64(stat.st_nlink) == entry.sourceLinkCount
            && UInt16(stat.st_mode & mode_t(0o7777)) == entry.permissions
            && modificationTime(stat) == entry.modificationTime
            && changeTime(stat) == entry.sourceChangeTime
            && (entry.kind == .directory || UInt64(stat.st_size) == entry.byteCount)
    }

    private func stableSnapshot(_ lhs: stat, _ rhs: stat) -> Bool {
        sameObject(lhs, rhs)
            && lhs.st_size == rhs.st_size
            && lhs.st_nlink == rhs.st_nlink
            && lhs.st_mode == rhs.st_mode
            && modificationTime(lhs) == modificationTime(rhs)
            && changeTime(lhs) == changeTime(rhs)
    }

    private func sameObject(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino
    }

    private func identity(_ value: stat) -> FileIdentity {
        FileIdentity(device: UInt64(value.st_dev), inode: UInt64(value.st_ino))
    }

    private func modificationTime(_ value: stat) -> TimeInterval {
        TimeInterval(value.st_mtimespec.tv_sec) + TimeInterval(value.st_mtimespec.tv_nsec) / 1_000_000_000
    }

    private func changeTime(_ value: stat) -> TimeInterval {
        TimeInterval(value.st_ctimespec.tv_sec) + TimeInterval(value.st_ctimespec.tv_nsec) / 1_000_000_000
    }

    private func timestampsMatch(_ lhs: TimeInterval, _ rhs: TimeInterval) -> Bool {
        abs(lhs - rhs) <= 0.01
    }

    private func copyAndHash(from sourceFD: Int32, to targetFD: Int32) throws -> String {
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        while true {
            let count = read(sourceFD, &buffer, buffer.count)
            if count == 0 { break }
            guard count > 0 else { throw posixError() }
            hasher.update(data: Data(buffer[0..<count]))
            var offset = 0
            while offset < count {
                let written = buffer.withUnsafeBufferPointer {
                    write(targetFD, $0.baseAddress!.advanced(by: offset), count - offset)
                }
                guard written > 0 else { throw posixError() }
                offset += written
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func sha256(fd: Int32, size: UInt64) throws -> String {
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        var offset: off_t = 0
        while UInt64(offset) < size {
            let requested = min(buffer.count, Int(size - UInt64(offset)))
            let count = buffer.withUnsafeMutableBufferPointer {
                pread(fd, $0.baseAddress!, requested, offset)
            }
            guard count > 0 else { throw count == 0 ? MigrationError.sourceChanged("file shortened during read") : posixError() }
            hasher.update(data: Data(buffer[0..<count]))
            offset += off_t(count)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func readData(fd: Int32, size: UInt64) throws -> Data {
        guard size <= UInt64(Int.max) else { throw MigrationError.invalidManifest }
        var data = Data(count: Int(size))
        var offset: off_t = 0
        while UInt64(offset) < size {
            let requested = min(1024 * 1024, Int(size - UInt64(offset)))
            let count = data.withUnsafeMutableBytes { raw in
                pread(fd, raw.baseAddress!.advanced(by: Int(offset)), requested, offset)
            }
            guard count > 0 else { throw count == 0 ? MigrationError.sourceChanged("file shortened during read") : posixError() }
            offset += off_t(count)
        }
        return data
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let count = write(fd, base.advanced(by: offset), raw.count - offset)
                guard count > 0 else { throw posixError() }
                offset += count
            }
        }
    }

    private func synchronizeFile(_ fd: Int32) throws {
        guard fsync(fd) == 0 else { throw posixError() }
    }

    private func synchronizeDirectory(_ fd: Int32) throws {
        guard fsync(fd) == 0 else { throw posixError() }
    }

    private func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    private static func fingerprint(_ entries: [Entry]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return sha256(try encoder.encode(entries))
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func isAncestor(_ parent: URL, of child: URL) -> Bool {
        child.path.hasPrefix(parent.path.hasSuffix("/") ? parent.path : parent.path + "/")
    }
}
