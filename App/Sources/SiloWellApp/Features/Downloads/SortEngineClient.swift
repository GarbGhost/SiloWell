import Foundation
import Darwin
import SwiftUI

enum PythonRuntimeResolver {
    static let command = resolve() ?? "python3"

    static func resolve(
        pathEnvironment: String? = ProcessInfo.processInfo.environment["PATH"],
        fileManager: FileManager = .default,
        supportsRuntime: (String) -> Bool = isSupportedRuntime
    ) -> String? {
        let pathCandidates = (pathEnvironment ?? "")
            .split(separator: ":")
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent("python3").path }
        let candidates = pathCandidates + ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
        var seen = Set<String>()
        return candidates.first { candidate in
            guard candidate.hasPrefix("/"), seen.insert(candidate).inserted,
                  fileManager.isExecutableFile(atPath: candidate) else { return false }
            return supportsRuntime(candidate)
        }
    }

    private static func isSupportedRuntime(_ executable: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-B", "-c", "import sys; print('%d.%d' % sys.version_info[:2])"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let result = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let version = String(data: result, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            let parts = version.split(separator: ".").compactMap { Int($0) }
            guard parts.count >= 2 else { return false }
            return parts[0] > 3 || (parts[0] == 3 && parts[1] >= 10)
        } catch {
            return false
        }
    }
}

struct SortHistoryResponse: Decodable {
    let operations: [SortHistoryItem]
}

struct SortHistoryItem: Decodable, Identifiable, Sendable {
    let id: String
    let oldName: String
    let newName: String
    let category: String
    let timestamp: String
    let event: String
    let undoable: Bool
    let independentVersion: Int?
    let fileID: String?
    let currentName: String?
    let manualName: String?
    let needsManualName: Bool?
    let currentLocation: String?
    let currentPath: String?
    let nameIsRenamed: Bool?
    let isCategorized: Bool?
    let nameActionAvailable: Bool?
    let nameReason: String?
    let locationActionAvailable: Bool?
    let locationReason: String?
    let fileExists: Bool?
    let classificationReasonKey: String?
    let fileKind: String?

    enum CodingKeys: String, CodingKey {
        case id, category, timestamp, event, undoable
        case independentVersion = "independent_version"
        case fileID = "file_id"
        case currentName = "current_name"
        case manualName = "manual_name"
        case needsManualName = "needs_manual_name"
        case currentLocation = "current_location"
        case currentPath = "current_path"
        case nameIsRenamed = "name_is_renamed"
        case isCategorized = "is_categorized"
        case nameActionAvailable = "name_action_available"
        case nameReason = "name_reason"
        case locationActionAvailable = "location_action_available"
        case locationReason = "location_reason"
        case fileExists = "file_exists"
        case classificationReasonKey = "classification_reason_key"
        case fileKind = "file_kind"
        case oldName = "old_name"
        case newName = "new_name"
    }

    func formattedDate(locale: Locale) -> String {
        guard let date = SortHistoryOrder.date(from: timestamp) else { return timestamp }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    var formattedDate: String { formattedDate(locale: Locale(identifier: "ru")) }

    func stateDescription(locale: Locale) -> String {
        if !(independentVersion == 1 || independentVersion == 2 || independentVersion == 3) && undoable { return SiloWellLocalization.text("history.legacy", locale: locale) }
        switch event {
        case "undone": return SiloWellLocalization.text("history.undone", locale: locale)
        case "failed", "undo_failed": return SiloWellLocalization.text("history.failed", locale: locale)
        case "planned", "undo_planned": return SiloWellLocalization.text("history.incomplete", locale: locale)
        default: return SiloWellLocalization.text(undoable ? "history.undoable" : "history.changed", locale: locale)
        }
    }

    var stateDescription: String { stateDescription(locale: Locale(identifier: "ru")) }

    var stateSymbol: String {
        switch event {
        case "undone": return "checkmark.circle.fill"
        case "failed", "undo_failed": return "exclamationmark.triangle.fill"
        case "planned", "undo_planned": return "clock.fill"
        default: return undoable ? "arrow.uturn.backward.circle" : "checkmark.circle"
        }
    }

    var stateColor: Color {
        switch event {
        case "undone": return .green
        case "failed", "undo_failed": return .red
        case "planned", "undo_planned": return .orange
        default: return undoable ? .blue : .secondary
        }
    }

    var independentCard: IndependentHistoryCardItem? {
        guard independentVersion == 1 || independentVersion == 2 || independentVersion == 3,
              ["applied", "independent_committed", "independent_aborted"].contains(event),
              let currentName, let currentLocation,
              let nameIsRenamed, let isCategorized else { return nil }
        return IndependentHistoryCardItem(
            id: id, currentName: currentName, originalName: oldName, renamedName: newName,
            manualName: manualName ?? "", needsManualName: needsManualName ?? (oldName == newName && manualName?.isEmpty != false),
            currentPath: currentPath ?? "\(currentLocation)/\(currentName)", category: category, nameIsRenamed: nameIsRenamed, isCategorized: isCategorized,
            canRename: oldName != newName || !(manualName ?? "").isEmpty || (needsManualName ?? false),
            canMove: category != "Downloads",
            nameActionAvailable: nameActionAvailable ?? false,
            nameReason: nameReason ?? "Действие временно недоступно",
            locationActionAvailable: locationActionAvailable ?? false,
            locationReason: locationReason ?? "Действие временно недоступно",
            fileExists: fileExists ?? false,
            classificationReasonKey: classificationReasonKey
        )
    }
}

struct IndependentHistoryCardItem: Identifiable {
    let id: String
    let currentName: String
    let originalName: String
    let renamedName: String
    let manualName: String
    let needsManualName: Bool
    let currentPath: String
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
    let classificationReasonKey: String?

    var name: String { currentName }
    var currentLocationTitle: String { isCategorized ? category : "Загрузки" }
    var nameActionVisible: Bool { nameActionAvailable }
    var locationActionVisible: Bool { locationActionAvailable }
    var nameActionTitle: String { needsManualName ? "Переименовать…" : (nameIsRenamed ? "Исходное имя" : "Новое имя") }
    var nameActionAccessibilityTitle: String { needsManualName ? "Задать имя вручную" : (nameIsRenamed ? "Вернуть исходное имя" : "Применить новое имя") }
    var locationActionTitle: String { isCategorized ? "В Загрузки" : "В \(category)" }
    var locationActionAccessibilityTitle: String { isCategorized ? "Вернуть в Загрузки" : "Переместить в \(category)" }
    var nameActionInactiveTitle: String {
        if nameReason == "Переименование недоступно для этого типа" { return nameReason }
        return needsManualName ? "Переименовать…" : "Имя недоступно"
    }
    var locationActionInactiveTitle: String { "Расположение недоступно" }
    var nameUnavailableMessage: String { nameReason.isEmpty ? "Действие недоступно" : nameReason }
    var locationUnavailableMessage: String { locationReason.isEmpty ? "Действие недоступно" : locationReason }
}

/// Builds every Python invocation used by Downloads UI with one consistent path contract.
struct SortEngineClient {
    let scriptURL: URL
    let downloadsDirectory: URL
    let dataDirectory: URL
    let pythonCommand: String
    let baseEnvironment: [String: String]

    init(
        context: DownloadsRuntimeContext,
        pythonCommand: String = "python3",
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        scriptURL = context.sorterScript
        downloadsDirectory = context.downloadsDirectory
        dataDirectory = context.dataDirectory
        self.pythonCommand = pythonCommand
        var environment = baseEnvironment
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        if context.isIsolatedTest {
            environment["TMPDIR"] = context.temporaryDirectory.path
            environment["SMART_DOWNLOADS_TEST_MODE"] = "1"
            environment["SMART_DOWNLOADS_SANDBOX_ROOT"] = context.sandboxRoot.path
            environment["SMART_DOWNLOADS_PROJECT_ROOT"] = context.projectRoot.path
            environment["PYTHONDONTWRITEBYTECODE"] = "1"
        }
        self.baseEnvironment = environment
    }

    init(
        scriptURL: URL,
        downloadsDirectory: URL,
        dataDirectory: URL,
        pythonCommand: String = "python3",
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.scriptURL = scriptURL
        self.downloadsDirectory = downloadsDirectory
        self.dataDirectory = dataDirectory
        self.pythonCommand = pythonCommand
        var environment = baseEnvironment
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        self.baseEnvironment = environment
    }

    func execute(arguments: [String]) -> (data: Data, exitCode: Int32) {
        NativeSortEngine.execute(
            arguments: arguments,
            downloadsDirectory: downloadsDirectory,
            dataDirectory: dataDirectory
        )
    }

    func makeProcess(arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [pythonCommand, "-B", scriptURL.path] + arguments
        process.environment = baseEnvironment.merging([
            "SMART_DOWNLOADS_DOWNLOADS": downloadsDirectory.path,
            "SMART_DOWNLOADS_DATA": dataDirectory.path
        ]) { _, replacement in replacement }
        return process
    }

    func routes(to context: DownloadsRuntimeContext) -> Bool {
        scriptURL.standardizedFileURL == context.sorterScript.standardizedFileURL
            && downloadsDirectory.standardizedFileURL == context.downloadsDirectory.standardizedFileURL
            && dataDirectory.standardizedFileURL == context.dataDirectory.standardizedFileURL
            && (!context.isIsolatedTest || baseEnvironment["TMPDIR"] == context.temporaryDirectory.path)
            && (!context.isIsolatedTest
                || baseEnvironment["SMART_DOWNLOADS_TEST_MODE"] == "1"
                    && baseEnvironment["SMART_DOWNLOADS_SANDBOX_ROOT"] == context.sandboxRoot.path)
    }

    static func automaticSortClient(
        context: DownloadsRuntimeContext,
        downloadsDirectory: URL,
        dataDirectory: URL,
        sorterScript: URL
    ) -> SortEngineClient? {
        guard downloadsDirectory.standardizedFileURL == context.downloadsDirectory.standardizedFileURL,
              dataDirectory.standardizedFileURL == context.dataDirectory.standardizedFileURL,
              sorterScript.standardizedFileURL == context.sorterScript.standardizedFileURL
        else { return nil }

        let client = SortEngineClient(context: context)
        return client.routes(to: context) ? client : nil
    }
}


enum SortHistoryColumn: String, CaseIterable, Identifiable, Equatable {
    case name, date, size, type
    var id: String { rawValue }
}

enum SortHistoryPreset: String, CaseIterable, Identifiable {
    case newestFirst
    case oldestFirst
    case nameAscending
    case nameDescending
    case smallestFirst
    case largestFirst
    case fileType
    case fileTypeReverse

    var id: String { rawValue }
    var order: SortHistoryOrder {
        switch self {
        case .newestFirst: .newestFirst
        case .oldestFirst: .oldestFirst
        case .nameAscending: SortHistoryOrder(column: .name, ascending: true)
        case .nameDescending: SortHistoryOrder(column: .name, ascending: false)
        case .smallestFirst: SortHistoryOrder(column: .size, ascending: true)
        case .largestFirst: SortHistoryOrder(column: .size, ascending: false)
        case .fileType: .fileType
        case .fileTypeReverse: SortHistoryOrder(column: .type, ascending: false)
        }
    }
    var titleKey: String {
        switch self {
        case .newestFirst: "history.newest"
        case .oldestFirst: "history.oldest"
        case .nameAscending: "history.nameAscending"
        case .nameDescending: "history.nameDescending"
        case .smallestFirst: "history.smallestFirst"
        case .largestFirst: "history.largestFirst"
        case .fileType: "history.fileType"
        case .fileTypeReverse: "history.fileTypeReverse"
        }
    }
}

enum SortHistoryFilenameLayout {
    static let maximumLines = 3
}

struct SortHistoryToolbarState: Equatable {
    let isTestMode: Bool
    let hasEntries: Bool
    let operationInProgress: Bool

    var showsClearHistory: Bool { true }
    var canClearHistory: Bool { !isTestMode && hasEntries && !operationInProgress }
}

struct SortHistoryOrder: Equatable {
    var column: SortHistoryColumn
    var ascending: Bool

    static let newestFirst = SortHistoryOrder(column: .date, ascending: false)
    static let oldestFirst = SortHistoryOrder(column: .date, ascending: true)
    static let fileType = SortHistoryOrder(column: .type, ascending: true)

    mutating func select(_ column: SortHistoryColumn) {
        if self.column == column {
            ascending.toggle()
        } else {
            self.column = column
            ascending = column != .date
        }
    }

    static func ordered(
        _ entries: [SortHistoryItem],
        by order: SortHistoryOrder,
        locale: Locale = .current,
        fileSize: (SortHistoryItem) -> Int64? = { _ in nil }
    ) -> [SortHistoryItem] {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let wholeSecondsFormatter = ISO8601DateFormatter()
        wholeSecondsFormatter.formatOptions = [.withInternetDateTime]
        let prepared = entries.enumerated().map { index, item in
            (
                index: index,
                item: item,
                name: name(item),
                date: fractionalFormatter.date(from: item.timestamp)
                    ?? wholeSecondsFormatter.date(from: item.timestamp),
                size: fileSize(item),
                type: type(item)
            )
        }
        return prepared.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch order.column {
            case .name:
                comparison = compare(lhs.name, rhs.name, locale: locale)
            case .date:
                comparison = compareOptional(lhs.date, rhs.date, ascending: order.ascending)
            case .size:
                comparison = compareOptional(lhs.size, rhs.size, ascending: order.ascending)
            case .type:
                comparison = compareOptionalStrings(lhs.type, rhs.type, ascending: order.ascending, locale: locale)
            }

            if comparison == .orderedSame {
                let nameComparison = compare(lhs.name, rhs.name, locale: locale)
                return nameComparison == .orderedSame ? lhs.index < rhs.index : nameComparison == .orderedAscending
            }
            if order.column == .date || order.column == .size || order.column == .type {
                return comparison == .orderedAscending
            }
            return order.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }.map(\.item)
    }

    static func date(from timestamp: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: timestamp) { return date }

        let wholeSeconds = ISO8601DateFormatter()
        wholeSeconds.formatOptions = [.withInternetDateTime]
        return wholeSeconds.date(from: timestamp)
    }

    private static func name(_ item: SortHistoryItem) -> String {
        if let currentName = item.currentName, !currentName.isEmpty { return currentName }
        return item.newName.isEmpty ? item.oldName : item.newName
    }

    private static func type(_ item: SortHistoryItem) -> String? {
        let ext = URL(fileURLWithPath: name(item)).pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }
        switch ext {
        case "jpg", "jpeg": return "jpeg"
        case "tif", "tiff": return "tiff"
        case "htm", "html": return "html"
        case "yml", "yaml": return "yaml"
        default: return ext
        }
    }

    private static func compare(_ lhs: String, _ rhs: String, locale: Locale) -> ComparisonResult {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive, .numeric], range: nil, locale: locale)
    }

    private static func compareOptional<Value: Comparable>(
        _ lhs: Value?, _ rhs: Value?, ascending: Bool
    ) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (lhs?, rhs?):
            if lhs == rhs { return .orderedSame }
            let result: ComparisonResult = lhs < rhs ? .orderedAscending : .orderedDescending
            return ascending ? result : (result == .orderedAscending ? .orderedDescending : .orderedAscending)
        }
    }

    private static func compareOptionalStrings(
        _ lhs: String?, _ rhs: String?, ascending: Bool, locale: Locale
    ) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (lhs?, rhs?):
            let result = compare(lhs, rhs, locale: locale)
            guard !ascending else { return result }
            if result == .orderedAscending { return .orderedDescending }
            if result == .orderedDescending { return .orderedAscending }
            return result
        }
    }
}

enum SortHistoryFileMetadata {
    static func sizeBytes(for item: SortHistoryItem, root: URL, managedCategories: Set<String>) -> Int64? {
        var appBundleSizeCache: [String: Int64] = [:]
        return sizeBytes(for: item, root: root, managedCategories: managedCategories,
                         appBundleSizeCache: &appBundleSizeCache)
    }

    static func sizeBytes(for item: SortHistoryItem, root: URL, managedCategories: Set<String>,
                          appBundleSizeCache: inout [String: Int64]) -> Int64? {
        let normalizedRoot = root.standardizedFileURL
        var rootMetadata = stat()
        guard lstat(normalizedRoot.path, &rootMetadata) == 0,
              (rootMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { return nil }

        var relativePaths: [String] = []
        if let currentPath = item.currentPath, !currentPath.isEmpty {
            if currentPath.hasPrefix(normalizedRoot.path + "/") {
                relativePaths.append(String(currentPath.dropFirst(normalizedRoot.path.count + 1)))
            } else if !currentPath.hasPrefix("/") {
                relativePaths.append(currentPath.hasPrefix("Downloads/") ? String(currentPath.dropFirst("Downloads/".count)) : currentPath)
            }
        }

        let names = [item.currentName, item.newName, item.oldName].compactMap { $0 }
        for name in names where isSafeComponent(name) {
            if managedCategories.contains(item.category) {
                relativePaths.append("\(item.category)/\(name)")
            }
            relativePaths.append(name)
        }

        var seen = Set<String>()
        for relativePath in relativePaths where seen.insert(relativePath).inserted {
            let components = relativePath.split(separator: "/").map(String.init)
            guard components.count == 1 || (components.count == 2 && managedCategories.contains(components[0])),
                  let name = components.last, isSafeComponent(name) else { continue }

            let directory = components.count == 1
                ? normalizedRoot
                : normalizedRoot.appendingPathComponent(components[0], isDirectory: true)
            var directoryMetadata = stat()
            guard lstat(directory.path, &directoryMetadata) == 0,
                  (directoryMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { continue }

            let fileURL = directory.appendingPathComponent(name, isDirectory: false)
            var fileMetadata = stat()
            guard lstat(fileURL.path, &fileMetadata) == 0, fileMetadata.st_size >= 0 else { continue }
            if item.fileKind == "app_bundle" {
                guard URL(fileURLWithPath: name).pathExtension.caseInsensitiveCompare("app") == .orderedSame,
                      (fileMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { continue }
                if let cached = appBundleSizeCache[fileURL.path] { return cached }
                guard let size = try? AppBundleInspector.snapshot(at: fileURL).byteCount else { continue }
                appBundleSizeCache[fileURL.path] = size
                return size
            }
            guard (fileMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { continue }
            return Int64(fileMetadata.st_size)
        }
        return nil
    }

    private static func isSafeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\")
    }
}
