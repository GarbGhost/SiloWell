import CryptoKit
import Darwin
import Foundation
import ServiceManagement

/// A deliberately narrow admission path for the two explicit maintenance commands.
/// The ordinary production gate remains fail-closed.
struct OfflineDownloadsCutoverGate: DownloadsDataMigrationSafetyGate {
    enum LoginItemUncertainty: Equatable {
        case notFound
        case unknownStatus(Int)
        case readError(String)

        var reason: String {
            switch self {
            case .notFound: "SMAppService.mainApp: notFound (служба не найдена)"
            case .unknownStatus(let rawValue): "SMAppService.mainApp: неизвестный статус \(rawValue)"
            case .readError(let message): "SMAppService.mainApp: ошибка чтения статуса: \(message)"
            }
        }
    }

    enum LoginItemAssessment: Equatable {
        case notRegistered
        case restartPossible
        case indeterminate(LoginItemUncertainty)
    }

    /// Preserve the distinction between confirmed absence and an unavailable
    /// or unrecognized ServiceManagement state.
    static func assessLoginItem(status: SMAppService.Status) -> LoginItemAssessment {
        switch status {
        case .notRegistered: return .notRegistered
        case .enabled, .requiresApproval: return .restartPossible
        case .notFound: return .indeterminate(.notFound)
        @unknown default:
            return .indeterminate(.unknownStatus(status.rawValue))
        }
    }

    static func assessLoginItem(
        reading readStatus: () throws -> SMAppService.Status
    ) -> LoginItemAssessment {
        do {
            return assessLoginItem(status: try readStatus())
        } catch {
            return .indeterminate(.readError(error.localizedDescription))
        }
    }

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
    let loginItemAssessment: LoginItemAssessment
    let verifyIndependentSystemState: () throws -> Void
    let validateBeforeMigration: () throws -> Void

    func withQuiescentDownloads<T>(_ operation: () throws -> T) throws -> T {
        guard operatorConfirmed else { throw Failure.operatorConfirmationRequired }
        if phase == .complete, preparedBootSession == currentBootSession {
            throw Failure.rebootRequired
        }

        return try withExtendedLifetime(instanceLease) {
            let operationLease = try DownloadsMigrationOperationLease(lockURL: operationLockURL)
            return try withExtendedLifetime(operationLease) {
                switch loginItemAssessment {
                case .notRegistered:
                    break
                case .restartPossible:
                    throw Failure.knownRestartSource("SMAppService.mainApp")
                case .indeterminate(.notFound):
                    // notFound is not notRegistered. Continue only after the
                    // independent BTM, launchd and process audit succeeds.
                    break
                case .indeterminate(let uncertainty):
                    throw Failure.unsafeRestartSource(uncertainty.reason)
                }
                try verifyIndependentSystemState()
                let conflicts = try Self.launchAgentConflicts(in: launchAgentDirectories)
                if let first = conflicts.first { throw Failure.knownRestartSource(first) }
                try validateBeforeMigration()
                return try operation()
            }
        }
    }

    /// Apple's protected /System/Library is covered by the independent runtime
    /// audit, not interpreted as a directory of third-party launch jobs.
    /// Explicit roots allow the same production selection to use synthetic fixtures.
    static func thirdPartyLaunchAgentDirectories(
        homeDirectory: URL,
        localLibraryDirectory: URL = URL(fileURLWithPath: "/Library", isDirectory: true)
    ) -> [URL] {
        [homeDirectory.appendingPathComponent("Library/LaunchAgents", isDirectory: true),
         localLibraryDirectory.appendingPathComponent("LaunchAgents", isDirectory: true),
         localLibraryDirectory.appendingPathComponent("LaunchDaemons", isDirectory: true)]
    }

    static func launchAgentConflicts(
        in directories: [URL],
        readData: (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) throws -> [String] {
        let signatures = ["tactra", "silowell", "com.local.smartdownloads", "downloadsautomation", "smart_downloads_data"]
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
                guard lstat(entry.path, &info) == 0 else {
                    throw Failure.unsafeRestartSource("\(entry.path): lstat failed (errno \(errno))")
                }
                guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                      (info.st_uid == getuid() || info.st_uid == 0) else {
                    throw Failure.unsafeRestartSource("\(entry.path): unsupported file type or owner (mode \(info.st_mode), uid \(info.st_uid))")
                }
                // This scanner only reads. A regular plist may have multiple
                // hard links (including Apple's restricted system plists).
                // Every directory entry still receives the full content scan.
                let data: Data
                do { data = try readData(entry) }
                catch {
                    let error = error as NSError
                    throw Failure.unsafeRestartSource("\(entry.path): read failed (\(error.domain):\(error.code), \(error.localizedDescription))")
                }
                var format = PropertyListSerialization.PropertyListFormat.xml
                let value: Any
                do {
                    value = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
                } catch {
                    let error = error as NSError
                    throw Failure.unsafeRestartSource("\(entry.path): plist decode failed (\(error.domain):\(error.code), \(error.localizedDescription))")
                }
                guard let plist = value as? [String: Any] else {
                    throw Failure.unsafeRestartSource("\(entry.path): plist root is not a dictionary")
                }
                // A decoded, strictly empty dictionary defines no launchd job.
                // File metadata/read/decode checks above still apply.
                if plist.isEmpty { continue }
                guard let label = plist["Label"] as? String,
                      !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw Failure.unsafeRestartSource("\(entry.path): missing or invalid Label")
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

/// Read-only checks for restart mechanisms and old Engine processes that do
/// not participate in the current operation lock. Empty or inaccessible
/// command output is an error, never evidence of a clean system.
enum OfflineDownloadsCutoverSystemAudit {
    static let legacySorterLabel = "com.local.smartdownloads"

    struct CommandResult: Equatable {
        let terminationStatus: Int32
        let output: String
    }

    typealias CommandRunner = (_ executable: String, _ arguments: [String], _ label: String) throws -> CommandResult

    static func verify(
        legacyStore: URL,
        userID: uid_t = getuid(),
        currentPID: pid_t = getpid(),
        commandRunner: CommandRunner? = nil
    ) throws {
        let runner = commandRunner ?? runCommand

        func output(_ executable: String, _ arguments: [String], _ label: String) throws -> String {
            let result = try run(executable, arguments, label, using: runner)
            guard result.terminationStatus == 0,
                  result.output.utf8.count <= 8 * 1024 * 1024,
                  !result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw unavailable("Проверка \(label) завершилась ошибкой или вернула неполные данные. Запустите maintenance-команду непосредственно из обычного Terminal, вне Codex sandbox.")
            }
            return result.output
        }

        let btm = try output("/usr/bin/sfltool", ["dumpbtm"], "Background Task Management")
        let guiTarget = "gui/\(userID)"
        let guiLaunchd = try output("/bin/launchctl", ["print", guiTarget], "пользовательский launchd")
        let systemLaunchd = try output("/bin/launchctl", ["print", "system"], "системный launchd")
        let disabledServices = try output(
            "/bin/launchctl", ["print-disabled", guiTarget], "disabled-сервисы пользовательского launchd"
        )
        let serviceTarget = "\(guiTarget)/\(legacySorterLabel)"
        let legacyService = try run(
            "/bin/launchctl", ["print", serviceTarget], "состояние исторического сортировщика", using: runner
        )
        let executables = try output("/bin/ps", ["-ww", "-axo", "pid=,comm="], "исполняемые файлы процессов")
        let processes = try output("/bin/ps", ["-ww", "-axo", "pid=,command="], "список процессов")

        try validate(
            btmOutput: btm,
            guiLaunchdOutput: guiLaunchd,
            systemLaunchdOutput: systemLaunchd,
            disabledServicesOutput: disabledServices,
            legacyServiceResult: legacyService,
            userID: userID,
            processOutput: processes,
            processExecutableOutput: executables,
            currentPID: currentPID,
            legacyStorePath: legacyStore.standardizedFileURL.path
        )
    }

    static func validate(
        btmOutput: String,
        guiLaunchdOutput: String,
        systemLaunchdOutput: String,
        disabledServicesOutput: String,
        legacyServiceResult: CommandResult,
        userID: uid_t,
        processOutput: String,
        processExecutableOutput: String,
        currentPID: pid_t,
        legacyStorePath: String
    ) throws {
        let outputs = [
            ("Background Task Management", btmOutput),
            ("пользовательский launchd", guiLaunchdOutput),
            ("системный launchd", systemLaunchdOutput),
            ("disabled-сервисы пользовательского launchd", disabledServicesOutput),
            ("список процессов", processOutput),
            ("исполняемые файлы процессов", processExecutableOutput)
        ]
        for (label, output) in outputs where output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw unavailable("Проверка \(label) вернула пустой результат. Запустите maintenance-команду непосредственно из обычного Terminal, вне Codex sandbox.")
        }

        guard try disabledServiceState(in: disabledServicesOutput) == "disabled" else {
            throw OfflineDownloadsCutoverGate.Failure.knownRestartSource(legacySorterLabel)
        }
        try requireLegacyServiceNotLoaded(legacyServiceResult, userID: userID)

        if containsRestartSignature(in: btmOutput) {
            throw OfflineDownloadsCutoverGate.Failure.knownRestartSource("запись BTM SiloWell/Tactra")
        }
        if guiLaunchdHasRestartSource(guiLaunchdOutput)
            || containsRestartSignature(in: systemLaunchdOutput) {
            throw OfflineDownloadsCutoverGate.Failure.knownRestartSource("загруженная служба launchd SiloWell/Tactra")
        }

        let executables = try processRows(processExecutableOutput)
        let commands = try processRows(processOutput)
        guard executables[currentPID] != nil, commands[currentPID] != nil else {
            throw unavailable("Снимки процессов не подтвердили текущий диагностический процесс.")
        }
        for (pid, executable) in executables where pid != currentPID {
            if isSiloWellProcess(executable) {
                throw OfflineDownloadsCutoverGate.Failure.knownRestartSource("процесс SiloWell/Tactra PID \(pid)")
            }
            if isPythonInterpreter(executable) {
                guard let command = commands[pid] else {
                    throw unavailable("Не удалось получить аргументы Python PID \(pid); повторите проверку.")
                }
                if isEngineProcess(command, executablePath: executable, legacyStorePath: legacyStorePath) {
                    throw OfflineDownloadsCutoverGate.Failure.knownRestartSource("процесс Engine PID \(pid)")
                }
            }
        }
        // A process appearing between the two snapshots must not be silently
        // admitted when its executable cannot yet be identified.
        if commands.contains(where: { pid, command in
            guard pid != currentPID, executables[pid] == nil else { return false }
            let candidate = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            return isSiloWellProcess(candidate)
                || isEngineProcess(command, executablePath: candidate, legacyStorePath: legacyStorePath)
        }) {
            throw unavailable("Состав процессов изменился между снимками; повторите проверку.")
        }
    }

    private static func processRows(_ output: String) throws -> [pid_t: String] {
        var result: [pid_t: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard fields.count == 2, let pid = Int32(fields[0]), pid >= 0,
                  result[pid] == nil else { throw unavailable("Некорректный или неоднозначный снимок процессов.") }
            result[pid] = String(fields[1]).trimmingCharacters(in: .whitespaces)
        }
        return result
    }

    private static func disabledServiceState(in output: String) throws -> String {
        let lines = output.components(separatedBy: .newlines)
        let headers = lines.indices.filter { lines[$0].trimmingCharacters(in: .whitespaces) == "disabled services = {" }
        guard headers.count == 1, let header = headers.first,
              lines[..<header].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            throw unavailable("Вывод launchctl print-disabled не содержит однозначной полной секции disabled services.")
        }
        let closings = lines.indices.filter { $0 > header && lines[$0].trimmingCharacters(in: .whitespaces) == "}" }
        guard closings.count == 1, let close = closings.first,
              lines[(close + 1)...].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            throw unavailable("Вывод launchctl print-disabled не содержит однозначной полной секции disabled services.")
        }

        var targetStates: [String] = []
        for line in lines[(header + 1)..<close] {
            let entry = line.trimmingCharacters(in: .whitespaces)
            guard !entry.isEmpty else { continue }
            let parts = entry.components(separatedBy: "=>")
            guard parts.count == 2 else {
                throw unavailable("Вывод launchctl print-disabled содержит строку неизвестного формата.")
            }
            let quotedLabel = parts[0].trimmingCharacters(in: .whitespaces)
            guard quotedLabel.count >= 3, quotedLabel.first == "\"", quotedLabel.last == "\"" else {
                throw unavailable("Вывод launchctl print-disabled содержит некорректную метку службы.")
            }
            let label = String(quotedLabel.dropFirst().dropLast())
            let state = parts[1].trimmingCharacters(in: .whitespaces)
            guard state == "disabled" || state == "enabled" else {
                throw unavailable("Вывод launchctl print-disabled содержит неизвестное состояние службы.")
            }
            if label == legacySorterLabel { targetStates.append(state) }
        }
        guard targetStates.count == 1, let state = targetStates.first else {
            throw unavailable("В launchctl print-disabled отсутствует однозначное состояние \(legacySorterLabel).")
        }
        return state
    }

    private static func requireLegacyServiceNotLoaded(_ result: CommandResult, userID: uid_t) throws {
        if result.terminationStatus == 0 {
            throw OfflineDownloadsCutoverGate.Failure.knownRestartSource(legacySorterLabel)
        }
        let target = "gui/\(userID)/\(legacySorterLabel)"
        let acceptedDiagnostics = [
            "Could not find service \"\(target)\" in domain for user gui: \(userID)",
            "Could not find service \"\(legacySorterLabel)\" in domain for user gui: \(userID)"
        ]
        // stdout and stderr share one pipe. launchctl may prefix its precise
        // absence diagnostic with "Bad request."; accept only that known extra.
        let lines = result.output.components(separatedBy: .newlines)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
        let absenceLines = lines.filter { acceptedDiagnostics.contains($0) }
        guard result.terminationStatus == 113,
              absenceLines.count == 1,
              lines.count <= 2,
              lines.allSatisfy({ acceptedDiagnostics.contains($0) || $0 == "Bad request." }) else {
            throw unavailable("Проверка launchctl print для \(target) не подтвердила ожидаемое отсутствие службы (код \(result.terminationStatus)).")
        }
    }

    private static func guiLaunchdHasRestartSource(_ output: String) -> Bool {
        let lines = output.components(separatedBy: .newlines)
        let signatureIndices = lines.indices.filter { index in
            containsRestartSignature(in: lines[index])
        }
        guard !signatureIndices.isEmpty else { return false }

        let headers = lines.indices.filter { lines[$0].trimmingCharacters(in: .whitespaces) == "disabled services = {" }
        guard headers.count == 1, let header = headers.first,
              let close = lines.indices.first(where: { $0 > header && lines[$0].trimmingCharacters(in: .whitespaces) == "}" }) else {
            return true
        }
        let allowedDisabledEntry = "\"\(legacySorterLabel)\" => disabled"
        for index in signatureIndices {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if index > header, index < close, line == allowedDisabledEntry { continue }
            return true
        }
        return false
    }

    private static func run(
        _ executable: String,
        _ arguments: [String],
        _ label: String,
        using runner: CommandRunner
    ) throws -> CommandResult {
        do { return try runner(executable, arguments, label) }
        catch let failure as OfflineDownloadsCutoverGate.Failure { throw failure }
        catch {
            throw unavailable("Проверка \(label) недоступна: \(error.localizedDescription). Запустите maintenance-команду непосредственно из обычного Terminal, вне Codex sandbox.")
        }
    }

    static func runCommand(_ executable: String, _ arguments: [String], _ label: String) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do { try process.run() }
        catch {
            throw unavailable("Проверка \(label) недоступна: \(error.localizedDescription). Запустите maintenance-команду непосредственно из обычного Terminal, вне Codex sandbox.")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit,
              data.count <= 8 * 1024 * 1024,
              let text = String(data: data, encoding: .utf8) else {
            throw unavailable("Проверка \(label) завершилась ошибкой или вернула неполные данные. Запустите maintenance-команду непосредственно из обычного Terminal, вне Codex sandbox.")
        }
        return CommandResult(terminationStatus: process.terminationStatus, output: text)
    }

    private static func containsRestartSignature(in output: String) -> Bool {
        let text = output.lowercased()
        return ["com.silowell.app", "com.tactra.app", legacySorterLabel, "silowell", "tactra", "downloadsautomation", "smart_downloads_data"]
            .contains(where: { text.contains($0) })
    }

    private static func isSiloWellProcess(_ executablePath: String) -> Bool {
        ["silowell", "tactra"].contains(URL(fileURLWithPath: executablePath).lastPathComponent.lowercased())
    }

    private static func isPythonInterpreter(_ executablePath: String) -> Bool {
        let name = URL(fileURLWithPath: executablePath).lastPathComponent.lowercased()
        return name == "python" || name.range(of: #"^python[23](?:\.[0-9]+)*$"#, options: .regularExpression) != nil
    }

    private static func isEngineProcess(_ command: String, executablePath: String, legacyStorePath: String) -> Bool {
        guard isPythonInterpreter(executablePath) else { return false }
        // Preserve conservative detection for an actual Python process even
        // when inline code/options obscure the script argument's boundaries.
        let text = command.lowercased()
        if (text.contains("/engine/") && ["sort.py", "safe_rename.py", "rename_journal.py", "independent_history.py"].contains(where: text.contains))
            || (!legacyStorePath.isEmpty && text.contains(legacyStorePath.lowercased())) { return true }
        var arguments = command.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !arguments.isEmpty else { return false }
        // ps prints argv without shell quoting. Recognize the interpreter from
        // comm, not from strings inside a shell's -c payload.
        if command.hasPrefix(executablePath + " ") {
            arguments = command.dropFirst(executablePath.count).split(whereSeparator: \.isWhitespace).map(String.init)
        } else if !arguments[0].hasSuffix(".py") {
            arguments.removeFirst()
        }
        if let first = arguments.first, (first.hasPrefix("-m") || first.hasPrefix("-c")), first.count > 2 {
            arguments = [String(first.prefix(2)), String(first.dropFirst(2))] + arguments.dropFirst()
        }
        while let first = arguments.first {
            if first == "-c" {
                // Python inline code mentioning a known Engine remains unsafe:
                // unlike shell text, it can execute that Engine in this PID.
                let code = arguments.dropFirst().joined(separator: " ").lowercased()
                return (code.contains("/engine/") && ["sort.py", "safe_rename.py", "rename_journal.py", "independent_history.py"].contains(where: code.contains))
                    || (!legacyStorePath.isEmpty && code.contains(legacyStorePath.lowercased()))
            }
            if first == "-m" {
                let knownModule = arguments.dropFirst().first.map { ["engine.sort", "engine.safe_rename", "engine.rename_journal", "engine.independent_history"].contains($0.lowercased()) } ?? false
                return knownModule || (!legacyStorePath.isEmpty && arguments.joined(separator: " ").lowercased().contains(legacyStorePath.lowercased()))
            }
            if first == "-W" || first == "-X" {
                guard arguments.count >= 2 else { return false }
                arguments.removeFirst(2); continue
            }
            if first == "--" { arguments.removeFirst(); break }
            if first.hasPrefix("-") { arguments.removeFirst(); continue }
            break
        }
        // A script path may contain spaces; its .py suffix ends the path.
        guard let end = arguments.firstIndex(where: { $0.hasSuffix(".py") }) else { return false }
        let script = arguments[...end].joined(separator: " ").lowercased()
        let scripts = ["sort.py", "safe_rename.py", "rename_journal.py", "independent_history.py"]
        let knownScript = script.contains("/engine/") && scripts.contains(URL(fileURLWithPath: script).lastPathComponent)
        let referencesLegacyStore = !legacyStorePath.isEmpty && arguments.dropFirst(end + 1).joined(separator: " ").lowercased().contains(legacyStorePath.lowercased())
        return knownScript || referencesLegacyStore
    }

    private static func unavailable(_ message: String) -> OfflineDownloadsCutoverGate.Failure {
        .unsafeRestartSource(message)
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
    let loginItemAssessment: OfflineDownloadsCutoverGate.LoginItemAssessment
    let verifyIndependentSystemState: () throws -> Void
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
                    backupReceiptSHA256: try Self.receiptDigest(at: backupRoot)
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
        guard let sourceComparison = DownloadsDataMigration.SourceComparison.afterConfirmedReboot(
            preparedBootSession: record.bootSession, currentBootSession: currentBootSession
        ) else { throw Failure.preparationRecordInvalid }

        let gate = makeGate(phase: .complete, preparedBootSession: record.bootSession) {
            try self.requireTrustedUndoState()
            guard case .completedMigration = try self.migration.inspectStore(
                from: self.roots.legacy, to: self.backupRoot, sourceComparison: sourceComparison),
                  try Self.receiptDigest(at: self.backupRoot) == record.backupReceiptSHA256 else {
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

    /// Ordinary launches may see a different dev_t after a later boot. Permit
    /// that one metadata difference only when the protected preparation record
    /// still binds an intact backup that matches the immutable legacy source.
    /// Any missing, malformed, same-boot, or unverifiable evidence keeps the
    /// normal strict source comparison.
    static func sourceComparisonForOrdinaryLaunch(
        roots: (legacy: URL, silowell: URL),
        backupRoot: URL,
        preparationRecordURL: URL,
        currentBootSession: String,
        migration: DownloadsDataMigration = DownloadsDataMigration()
    ) -> DownloadsDataMigration.SourceComparison {
        do {
            guard let record = try readPreparationRecord(at: preparationRecordURL),
                  record.formatVersion == 1,
                  let backupComparison = DownloadsDataMigration.SourceComparison.afterConfirmedReboot(
                    preparedBootSession: record.bootSession,
                    currentBootSession: currentBootSession
                  ),
                  let launchComparison = DownloadsDataMigration.SourceComparison.afterConfirmedRebootForOrdinaryLaunch(
                    preparedBootSession: record.bootSession,
                    currentBootSession: currentBootSession
                  ),
                  try receiptDigest(at: backupRoot) == record.backupReceiptSHA256,
                  case .completedMigration = try migration.inspectStore(
                    from: roots.legacy, to: backupRoot, sourceComparison: backupComparison
                  ) else {
                return .strict
            }
            return launchComparison
        } catch {
            return .strict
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
            loginItemAssessment: loginItemAssessment,
            verifyIndependentSystemState: verifyIndependentSystemState,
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

    private static func receiptDigest(at root: URL) throws -> String {
        let receipt = root.appendingPathComponent(DownloadsDataMigration.completionReceiptName)
        let values = try receipt.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw Failure.backupConflict
        }
        return SHA256.hash(data: try Data(contentsOf: receipt)).map { String(format: "%02x", $0) }.joined()
    }

    private func readPreparationRecord() throws -> PreparationRecord? {
        try Self.readPreparationRecord(at: preparationRecordURL)
    }

    private static func readPreparationRecord(at url: URL) throws -> PreparationRecord? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let parent = url.deletingLastPathComponent().standardizedFileURL
        guard parent.resolvingSymlinksInPath().standardizedFileURL == parent else {
            throw Failure.unsafePreparationPath(parent.path)
        }
        var info = stat()
        guard lstat(url.path, &info) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_uid == getuid(), info.st_nlink == 1,
              (info.st_mode & 0o077) == 0 else {
            throw Failure.preparationRecordInvalid
        }
        do { return try JSONDecoder().decode(PreparationRecord.self, from: Data(contentsOf: url)) }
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
        loginItemAssessment: OfflineDownloadsCutoverGate.LoginItemAssessment,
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
            launchAgentDirectories: launchAgentDirectories ?? OfflineDownloadsCutoverGate.thirdPartyLaunchAgentDirectories(
                homeDirectory: homeDirectory
            ),
            loginItemAssessment: loginItemAssessment,
            verifyIndependentSystemState: {
                try OfflineDownloadsCutoverSystemAudit.verify(legacyStore: roots.legacy)
            },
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
