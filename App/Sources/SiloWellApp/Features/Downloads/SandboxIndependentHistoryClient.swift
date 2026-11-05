import Foundation

struct SandboxIndependentHistoryResponse: Decodable {
    let operations: [SandboxIndependentHistoryItem]
}

struct SandboxIndependentHistoryItem: Decodable, Identifiable {
    let id: String
    let name: String
    let currentPath: String?
    let originalName: String
    let renamedName: String
    let category: String
    let nameIsRenamed: Bool
    let isCategorized: Bool
    let canRename: Bool
    let canMove: Bool
    let nameActionAvailable: Bool
    let nameReason: String
    let locationActionAvailable: Bool
    let locationReason: String
    let fileExists: Bool
    let watcherSuppressed: Bool
    let classificationReasonKey: String?

    enum CodingKeys: String, CodingKey {
        case id, name, category
        case currentPath = "current_path"
        case originalName = "original_name"
        case renamedName = "renamed_name"
        case nameIsRenamed = "name_is_renamed"
        case isCategorized = "is_categorized"
        case canRename = "can_rename"
        case canMove = "can_move"
        case nameActionAvailable = "name_action_available"
        case nameReason = "name_reason"
        case locationActionAvailable = "location_action_available"
        case locationReason = "location_reason"
        case fileExists = "file_exists"
        case watcherSuppressed = "watcher_suppressed"
        case classificationReasonKey = "classification_reason_key"
    }

    var currentLocationTitle: String { isCategorized ? category : "Загрузки" }
    var nameActionVisible: Bool { nameActionAvailable }
    var locationActionVisible: Bool { locationActionAvailable }
    var nameActionTitle: String { nameIsRenamed ? "Исходное имя" : "Новое имя" }
    var nameActionAccessibilityTitle: String { nameIsRenamed ? "Вернуть исходное имя" : "Применить новое имя" }
    var locationActionTitle: String { isCategorized ? "В Загрузки" : "В \(category)" }
    var locationActionAccessibilityTitle: String { isCategorized ? "Вернуть в Загрузки" : "Переместить в \(category)" }
    var nameActionInactiveTitle: String { "Имя недоступно" }
    var locationActionInactiveTitle: String { "Расположение недоступно" }
    var nameUnavailableMessage: String { nameReason.isEmpty ? "Действие недоступно" : nameReason }
    var locationUnavailableMessage: String { locationReason.isEmpty ? "Действие недоступно" : locationReason }

    var independentCard: IndependentHistoryCardItem {
        IndependentHistoryCardItem(
            id: id, currentName: name, originalName: originalName, renamedName: renamedName,
            manualName: "", needsManualName: false,
            currentPath: currentPath ?? "\(currentLocationTitle)/\(name)",
            category: category, nameIsRenamed: nameIsRenamed, isCategorized: isCategorized,
            canRename: canRename, canMove: canMove,
            nameActionAvailable: nameActionAvailable, nameReason: nameReason,
            locationActionAvailable: locationActionAvailable, locationReason: locationReason,
            fileExists: fileExists, classificationReasonKey: classificationReasonKey
        )
    }
}

struct SandboxIndependentHistoryClient {
    let context: DownloadsRuntimeContext
    let pythonCommand: String
    let runtimeDirectory: URL
    let bridgeScriptURL: URL
    private let bridgeSourceDirectory: URL

    var isEnabled: Bool { context.isIsolatedTest }

    init(
        context: DownloadsRuntimeContext,
        pythonCommand: String = PythonRuntimeResolver.command,
        runtimeDirectory: URL? = nil
    ) {
        self.context = context
        self.pythonCommand = pythonCommand
        self.runtimeDirectory = runtimeDirectory ?? context.sandboxRoot
            .appendingPathComponent("IndependentUndoRedoRuntime/Runtime", isDirectory: true)
        let fixture = context.sandboxRoot
            .appendingPathComponent("TestRuns/IndependentUndoRedoBridge-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("IndependentUndoRedoPrototype", isDirectory: true)
        self.bridgeScriptURL = fixture.appendingPathComponent("SwiftUIIntegration/bridge.py")
        self.bridgeSourceDirectory = context.projectRoot
            .appendingPathComponent("App/Tests/Fixtures/IndependentUndoRedoPrototype", isDirectory: true)
    }

    func history() throws -> [SandboxIndependentHistoryItem] {
        let data = try invoke(["--history"])
        return try JSONDecoder().decode(SandboxIndependentHistoryResponse.self, from: data).operations
    }

    func toggle(operationID: String, axis: String) throws -> [SandboxIndependentHistoryItem] {
        guard axis == "name" || axis == "location" else { throw ClientError.invalidAction }
        let data = try invoke(["--toggle", operationID, axis])
        return try JSONDecoder().decode(SandboxIndependentHistoryResponse.self, from: data).operations
    }

    private func invoke(_ action: [String]) throws -> Data {
        guard context.isIsolatedTest else { throw ClientError.testModeRequired }
        let base = context.sandboxRoot.standardizedFileURL
        let runtime = runtimeDirectory.standardizedFileURL
        guard runtime.path.hasPrefix(base.path + "/"),
              !runtime.pathComponents.contains(".."),
              runtime.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base.path + "/") else {
            throw ClientError.unsafePath
        }
        let bridge = bridgeScriptURL.standardizedFileURL
        let resolvedBridge = bridge.resolvingSymlinksInPath().standardizedFileURL
        guard bridge.path.hasPrefix(base.path + "/"),
              resolvedBridge.path.hasPrefix(base.path + "/") else {
            throw ClientError.unsafePath
        }
        try prepareBridgeIfNeeded()
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [pythonCommand, "-B", bridge.path, "--downloads-test-mode"] + action
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["TMPDIR"] = context.temporaryDirectory.path
        environment["SILOWELL_UNDOREDO_SANDBOX_ROOT"] = runtime.path
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            throw ClientError.launch(error.localizedDescription)
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
                ?? String(data: data, encoding: .utf8)
                ?? "Неизвестная ошибка sandbox-сервиса"
            throw ClientError.operation(message)
        }
        return data
    }

    private func prepareBridgeIfNeeded() throws {
        let projectRoot = context.projectRoot.standardizedFileURL
        let source = bridgeSourceDirectory.standardizedFileURL
        guard source.path.hasPrefix(projectRoot.path + "/"),
              source.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(projectRoot.path + "/") else {
            throw ClientError.unsafePath
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: bridgeScriptURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        for relativePath in ["prototype.py", "integration_adapter.py", "SwiftUIIntegration/bridge.py"] {
            let sourceFile = source.appendingPathComponent(relativePath)
            let destinationFile = bridgeScriptURL.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(relativePath)
            if !fileManager.fileExists(atPath: destinationFile.path) {
                try fileManager.copyItem(at: sourceFile, to: destinationFile)
            }
        }
    }

    enum ClientError: LocalizedError {
        case testModeRequired
        case unsafePath
        case invalidAction
        case launch(String)
        case operation(String)

        var errorDescription: String? {
            switch self {
            case .testModeRequired: return "Независимые Undo/Redo доступны только с --downloads-test-mode."
            case .unsafePath: return "Операция отклонена: сервис или данные вышли за пределы DownloadsSandbox."
            case .invalidAction: return "Неизвестное действие Undo/Redo."
            case .launch(let message): return "Не удалось запустить sandbox-сервис: \(message)"
            case .operation(let message): return message
            }
        }
    }
}
