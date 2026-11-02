import CryptoKit
import Darwin
import Foundation

/// A deliberately narrow admission path for the two explicit maintenance commands.
/// The ordinary production gate remains fail-closed.
struct OfflineDownloadsCutoverGate: DownloadsDataMigrationSafetyGate {
    enum Phase: Equatable {
        case prepare
        case complete
    }

    enum Failure: LocalizedError, Equatable {
        case operatorConfirmationRequired
        case rebootRequired
        case knownRestartSource(String)
        case unsafeRestartSource(String)
        case untrustedUndoState
        case unsafeLock
        case busy
        case system(Int32)

        var errorDescription: String? {
            switch self {
            case .operatorConfirmationRequired:
                "Подтвердите выполнение offline-процедуры отдельным параметром обслуживания."
            case .rebootRequired:
                "После подготовки требуется полное выключение и новая загрузка macOS."
            case .knownRestartSource(let source):
                "Обнаружен возможный автозапуск SiloWell/Engine: \(source). Отключите его и повторите проверку."
            case .unsafeRestartSource(let source):
                "Невозможно безопасно проверить источник автозапуска: \(source). Перенос остановлен."
            case .untrustedUndoState:
                "Состояние Undo не подтверждено. Хранилище не переключено, автоматическая сортировка останется выключенной."
            case .unsafeLock:
                "Файл блокировки миграции небезопасен."
            case .busy:
                "Другой экземпляр или Engine выполняет операцию. Повторите позже."
            case .system(let code):
                "Не удалось выполнить проверку offline-переноса (errno \(code))."
            }
        }
    }

    let instanceLease: SiloWellInstanceLease
    let operationLockURL: URL
    let phase: Phase
    let operatorConfirmed: Bool
    let preparedBootSession: String?
    let currentBootSession: String
    let launchAgentDirectories: [URL]
    let loginItemIsEnabled: Bool
    let validateBeforeMigration: () throws -> Void

    func withQuiescentDownloads<T>(_ operation: () throws -> T) throws -> T {
        guard operatorConfirmed else { throw Failure.operatorConfirmationRequired }
        if phase == .complete, preparedBootSession == currentBootSession {
            throw Failure.rebootRequired
        }

        return try withExtendedLifetime(instanceLease) {
            let operationLease = try DownloadsMigrationOperationLease(lockURL: operationLockURL)
            return try withExtendedLifetime(operationLease) {
                guard !loginItemIsEnabled else {
                    throw Failure.knownRestartSource("SMAppService.mainApp")
                }
                let conflicts = try Self.launchAgentConflicts(in: launchAgentDirectories)
                if let first = conflicts.first { throw Failure.knownRestartSource(first) }
                try validateBeforeMigration()
                return try operation()
            }
        }
    }

    static func launchAgentConflicts(in directories: [URL]) throws -> [String] {
        let signatures = ["tactra", "silowell", "downloadsautomation", "smart_downloads_data"]
        var conflicts: [String] = []
        for directory in directories {
            var rootInfo = stat()
            guard lstat(directory.path, &rootInfo) == 0 else {
                if errno == ENOENT { continue }
                throw Failure.system(errno)
            }
            guard (rootInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
                throw Failure.unsafeRestartSource(directory.path)
            }
            let entries: [URL]
            do {
                entries = try FileManager.default.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsSubdirectoryDescendants]
                )
            } catch {
                throw Failure.unsafeRestartSource(directory.path)
            }
            for entry in entries where entry.pathExtension == "plist" {
                var info = stat()
                guard lstat(entry.path, &info) == 0,
                      (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                      (info.st_uid == getuid() || info.st_uid == 0), info.st_nlink == 1 else {
                    throw Failure.unsafeRestartSource(entry.path)
                }
                let data: Data
                do { data = try Data(contentsOf: entry) }
                catch { throw Failure.unsafeRestartSource(entry.path) }
                var format = PropertyListSerialization.PropertyListFormat.xml
                guard let plist = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: &format
                ) as? [String: Any] else {
                    throw Failure.unsafeRestartSource(entry.path)
                }
                let launchValues = [plist["Label"], plist["Program"], plist["ProgramArguments"]]
                    .compactMap { $0 }
                let strings = Self.strings(in: launchValues).map { $0.lowercased() }
                if strings.contains(where: { value in
                    signatures.contains(where: { signature in value.contains(signature) })
                }) {
                    conflicts.append(entry.path)
                }
            }
        }
        return conflicts.sorted()
    }

    private static func strings(in value: Any) -> [String] {
        if let string = value as? String { return [string] }
        if let array = value as? [Any] { return array.flatMap(strings(in:)) }
        if let dictionary = value as? [String: Any] { return dictionary.values.flatMap(strings(in:)) }
        return []
    }
}

/// Two-step maintenance coordinator. It creates a receipted backup with the
/// existing migrator, binds it to a boot session, then publishes the live store
/// only after a later boot and a second integrity check.
struct OfflineDownloadsCutoverCoordinator {
    enum Failure: LocalizedError, Equatable {
        case legacyStoreUnavailable
        case destinationConflict
        case backupConflict
        case preparationRecordMissing
        case preparationRecordInvalid
        case sourceChangedSincePreparation
        case sourceChangedDuringMigration
        case undoStateUntrusted
        case invalidJournal(String, Int)
        case engineBusy
        case migrationFailed(String)
        case migrationDidNotSelectNewStore
        case unsafePreparationPath(String)
        case system(Int32)

        var errorDescription: String? {
            switch self {
            case .legacyStoreUnavailable: "Старое хранилище не найдено. Offline-подготовка не выполнена."
            case .destinationConflict: "Новое хранилище уже существует без подтверждённой квитанции."
            case .backupConflict: "Резервная копия отсутствует, повреждена или не совпадает с исходным хранилищем."
            case .preparationRecordMissing: "Сначала выполните отдельную команду подготовки offline-переноса."
            case .preparationRecordInvalid: "Запись подготовки повреждена или небезопасна."
            case .sourceChangedSincePreparation: "Старое хранилище изменилось после подготовки. Создайте новую резервную копию."
            case .sourceChangedDuringMigration: "Старое хранилище изменилось во время копирования. Исходные данные сохранены; повторите подготовку после проверки."
            case .undoStateUntrusted: "Состояние restoredFileIdentifiers не подтверждено; переключение запрещено."
            case .invalidJournal(let path, let line): "Журнал повреждён: \(path), строка \(line). Перенос остановлен."
            case .engineBusy: "Engine занят или состояние блокировки небезопасно. Перенос остановлен."
            case .migrationFailed(let reason): "Перенос остановлен без удаления исходного хранилища: \(reason)"
            case .migrationDidNotSelectNewStore: "После копирования новое хранилище не прошло проверку квитанции."
            case .unsafePreparationPath(let path): "Путь записи подготовки небезопасен: \(path)"
            case .system(let code): "Не удалось выполнить offline-перенос (errno \(code))."
            }
        }
    }

    private struct PreparationRecord: Codable, Equatable {
        let formatVersion: Int
        let bootSession: String
        let backupReceiptSHA256: String
    }

    let roots: (legacy: URL, silowell: URL)
    let backupRoot: URL
    let preparationRecordURL: URL
    let instanceLease: SiloWellInstanceLease
    let operationLockURL: URL
    let migration: DownloadsDataMigration
    let operatorConfirmed: Bool
    let currentBootSession: String
    let launchAgentDirectories: [URL]
    let loginItemIsEnabled: Bool
    let undoStateIsTrusted: () throws -> Bool

    func prepare() throws {
        guard operatorConfirmed else { throw OfflineDownloadsCutoverGate.Failure.operatorConfirmationRequired }
        let inspection: DownloadsDataMigration.StoreInspection
        do { inspection = try migration.inspectStore(from: roots.legacy, to: roots.silowell) }
        catch { throw translatedMigrationError(error) }
        guard inspection == .legacyAvailable else {
            if case .completedMigration = inspection { throw Failure.destinationConflict }
            if inspection == .cleanInstall { throw Failure.legacyStoreUnavailable }
            throw Failure.destinationConflict
        }

        let gate = makeGate(phase: .prepare, preparedBootSession: nil) {
            try self.requireTrustedUndoState()
            guard try self.migration.inspectStore(from: self.roots.legacy, to: self.roots.silowell) == .legacyAvailable else {
                throw Failure.destinationConflict
            }
        }

        // The inner migration uses this narrowly scoped permit only while the
        // outer gate already owns the instance and Engine locks.
        do {
            try gate.withQuiescentDownloads {
                let state = try migration.inspectStore(from: roots.legacy, to: backupRoot)
                if state == .legacyAvailable || state == .interruptedMigration {
                    _ = try migration.migrate(from: roots.legacy, to: backupRoot, using: ReentrantMigrationPermit())
                } else if case .completedMigration = state {
                    // Idempotent preparation: the existing receipt is verified below.
                } else {
                    throw Failure.backupConflict
                }
                guard case .completedMigration = try migration.inspectStore(from: roots.legacy, to: backupRoot) else {
                    throw Failure.backupConflict
                }
                let record = PreparationRecord(
                    formatVersion: 1,
                    bootSession: currentBootSession,
                    backupReceiptSHA256: try receiptDigest(at: backupRoot)
                )
                try writePreparationRecord(record)
            }
        } catch { throw translatedMigrationError(error) }
    }

    func complete() throws {
        guard operatorConfirmed else { throw OfflineDownloadsCutoverGate.Failure.operatorConfirmationRequired }
        guard let record = try readPreparationRecord() else { throw Failure.preparationRecordMissing }
        guard record.formatVersion == 1 else { throw Failure.preparationRecordInvalid }
        guard record.bootSession != currentBootSession else { throw OfflineDownloadsCutoverGate.Failure.rebootRequired }

        let gate = makeGate(phase: .complete, preparedBootSession: record.bootSession) {
            try self.requireTrustedUndoState()
            guard case .completedMigration = try self.migration.inspectStore(from: self.roots.legacy, to: self.backupRoot),
                  try self.receiptDigest(at: self.backupRoot) == record.backupReceiptSHA256 else {
                throw Failure.sourceChangedSincePreparation
            }
            let destinationState = try self.migration.inspectStore(from: self.roots.legacy, to: self.roots.silowell)
            guard destinationState == .legacyAvailable || destinationState == .interruptedMigration else {
                if case .completedMigration = destinationState { return }
                throw Failure.destinationConflict
            }
        }
        do { _ = try migration.migrate(from: roots.legacy, to: roots.silowell, using: gate) }
        catch { throw translatedMigrationError(error) }

        let bootstrap = DownloadsStorageBootstrap(instanceLease: instanceLease, operationLockURL: operationLockURL)
        guard bootstrap.resolve(
            legacyRoot: roots.legacy,
            silowellRoot: roots.silowell,
            intent: .ordinaryLaunch,
            safetyGate: ProductionDownloadsMigrationSafetyGate(instanceLease: instanceLease, operationLockURL: operationLockURL)
        ) == .selected(roots.silowell) else {
            throw Failure.migrationDidNotSelectNewStore
        }
    }

    private func makeGate(
        phase: OfflineDownloadsCutoverGate.Phase,
        preparedBootSession: String?,
        validate: @escaping () throws -> Void
    ) -> OfflineDownloadsCutoverGate {
        OfflineDownloadsCutoverGate(
            instanceLease: instanceLease,
            operationLockURL: operationLockURL,
            phase: phase,
            operatorConfirmed: operatorConfirmed,
            preparedBootSession: preparedBootSession,
            currentBootSession: currentBootSession,
            launchAgentDirectories: launchAgentDirectories,
            loginItemIsEnabled: loginItemIsEnabled,
            validateBeforeMigration: validate
        )
    }

    private func requireTrustedUndoState() throws {
        guard try undoStateIsTrusted() else { throw Failure.undoStateUntrusted }
    }

    private func translatedMigrationError(_ error: Error) -> Error {
        guard let error = error as? DownloadsDataMigration.MigrationError else { return error }
        switch error {
        case .legacySourceChangedAfterMigration:
            return Failure.sourceChangedSincePreparation
        case .sourceChanged:
            return Failure.sourceChangedDuringMigration
        case .corruptJournal(let path, let line):
            return Failure.invalidJournal(path, line)
        case .destinationAlreadyExists, .destinationChanged:
            return Failure.destinationConflict
        case .activeOperations:
            return Failure.engineBusy
        default:
            return Failure.migrationFailed(String(describing: error))
        }
    }

    private func receiptDigest(at root: URL) throws -> String {
        let receipt = root.appendingPathComponent(DownloadsDataMigration.completionReceiptName)
        let values = try receipt.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw Failure.backupConflict
        }
        return SHA256.hash(data: try Data(contentsOf: receipt)).map { String(format: "%02x", $0) }.joined()
    }

    private func readPreparationRecord() throws -> PreparationRecord? {
        guard FileManager.default.fileExists(atPath: preparationRecordURL.path) else { return nil }
        let parent = preparationRecordURL.deletingLastPathComponent().standardizedFileURL
        guard parent.resolvingSymlinksInPath().standardizedFileURL == parent else {
            throw Failure.unsafePreparationPath(parent.path)
        }
        var info = stat()
        guard lstat(preparationRecordURL.path, &info) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_uid == getuid(), info.st_nlink == 1,
              (info.st_mode & 0o077) == 0 else {
            throw Failure.preparationRecordInvalid
        }
        do { return try JSONDecoder().decode(PreparationRecord.self, from: Data(contentsOf: preparationRecordURL)) }
        catch { throw Failure.preparationRecordInvalid }
    }

    private func writePreparationRecord(_ record: PreparationRecord) throws {
        let parent = preparationRecordURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard parent.resolvingSymlinksInPath().standardizedFileURL == parent.standardizedFileURL else {
            throw Failure.unsafePreparationPath(parent.path)
        }
        var parentInfo = stat()
        guard lstat(parent.path, &parentInfo) == 0,
              (parentInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            throw Failure.unsafePreparationPath(parent.path)
        }
        let bytes = try JSONEncoder().encode(record)
        let fd = open(preparationRecordURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else {
            if errno == EEXIST {
                guard let existing = try readPreparationRecord(), existing == record else {
                    throw Failure.preparationRecordInvalid
                }
                return
            }
            throw Failure.system(errno)
        }
        defer { _ = close(fd) }
        var offset = 0
        try bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset < raw.count {
                let count = write(fd, base.advanced(by: offset), raw.count - offset)
                guard count > 0 else { throw Failure.system(errno) }
                offset += count
            }
        }
        guard fsync(fd) == 0 else { throw Failure.system(errno) }
        let directoryFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryFD >= 0 else { throw Failure.system(errno) }
        defer { _ = close(directoryFD) }
        guard fsync(directoryFD) == 0 else { throw Failure.system(errno) }
    }

    private struct ReentrantMigrationPermit: DownloadsDataMigrationSafetyGate {
        func withQuiescentDownloads<T>(_ operation: () throws -> T) throws -> T { try operation() }
    }
}

enum OfflineDownloadsCutoverCommand {
    static let prepareArgument = "--downloads-storage-cutover-prepare"
    static let completeArgument = "--downloads-storage-cutover-complete"
    static let confirmationArgument = "--confirm-offline-cutover"

    enum Mode: Equatable { case prepare, complete }

    static func requestedMode(arguments: [String]) -> Mode? {
        if arguments.contains(prepareArgument) { return .prepare }
        if arguments.contains(completeArgument) { return .complete }
        return nil
    }

    static func execute(
        mode: Mode,
        arguments: [String],
        bundleURL: URL,
        bundleIdentifier: String?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        operationLockURL: URL = DownloadsMigrationOperationLease.productionURL,
        launchAgentDirectories: [URL]? = nil,
        currentBootSession: String? = nil,
        loginItemIsEnabled: Bool = false,
        undoStateIsTrusted: @escaping () throws -> Bool
    ) throws {
        guard bundleURL.standardizedFileURL.path == "/Applications/SiloWell.app",
              bundleIdentifier == UserDefaultsMigration.targetBundleIdentifier else {
            throw CommandError.installedAppRequired
        }
        guard arguments.contains(confirmationArgument) else {
            throw OfflineDownloadsCutoverGate.Failure.operatorConfirmationRequired
        }
        guard !arguments.contains(DownloadsRuntimeContext.testModeArgument) else {
            throw CommandError.testModeForbidden
        }
        let support = homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        let roots = DownloadsStorageBootstrap.storageRoots(applicationSupport: support)
        let backup = roots.silowell.deletingLastPathComponent()
            .appendingPathComponent("DownloadsAutomation-PreCutoverBackup", isDirectory: true)
        let record = roots.silowell.deletingLastPathComponent()
            .appendingPathComponent("DownloadsMigrationCutover/Prepared.json")
        let bootSession = try currentBootSession ?? systemBootSession()
        let lockAcquisition = SiloWellInstanceLease.acquire(
            mode: .regular,
            projectRoot: roots.legacy.appendingPathComponent("Runtime", isDirectory: true)
        )
        guard case .acquired(let lease) = lockAcquisition else { throw CommandError.instanceLockUnavailable }
        let coordinator = OfflineDownloadsCutoverCoordinator(
            roots: roots,
            backupRoot: backup,
            preparationRecordURL: record,
            instanceLease: lease,
            operationLockURL: operationLockURL,
            migration: DownloadsDataMigration(),
            operatorConfirmed: true,
            currentBootSession: bootSession,
            launchAgentDirectories: launchAgentDirectories ?? [
                homeDirectory.appendingPathComponent("Library/LaunchAgents", isDirectory: true),
                URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true)
            ],
            loginItemIsEnabled: loginItemIsEnabled,
            undoStateIsTrusted: undoStateIsTrusted
        )
        try withExtendedLifetime(lease) {
            switch mode {
            case .prepare: try coordinator.prepare()
            case .complete: try coordinator.complete()
            }
        }
    }

    static func systemBootSession() throws -> String {
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        let result = mib.withUnsafeMutableBufferPointer { buffer in
            sysctl(buffer.baseAddress, u_int(buffer.count), &boot, &size, nil, 0)
        }
        guard result == 0 else { throw OfflineCutoverGate.Failure.system(errno) }
        return "\(boot.tv_sec):\(boot.tv_usec)"
    }

    private enum CommandError: LocalizedError {
        case installedAppRequired
        case testModeForbidden
        case instanceLockUnavailable
        var errorDescription: String? {
            switch self {
            case .installedAppRequired: "Offline-перенос доступен только установленной /Applications/SiloWell.app."
            case .testModeForbidden: "Offline-перенос недоступен в тестовом режиме."
            case .instanceLockUnavailable: "Не удалось получить блокировку экземпляра SiloWell."
            }
        }
    }
}

private typealias OfflineCutoverGate = OfflineDownloadsCutoverGate
