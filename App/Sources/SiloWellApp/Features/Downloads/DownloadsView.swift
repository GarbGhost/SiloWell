import SwiftUI
import Foundation
import Dispatch
import Darwin
import AppKit
import os

private enum DownloadsUISignposts {
    static let log = OSLog(subsystem: "com.silowell.app", category: "DownloadsUI")
}

private final class ReadinessWorker: @unchecked Sendable {
    private var readiness = FileReadiness()

    func check(_ urls: [URL]) -> [(URL, FileReadiness.Status)] {
        urls.map { ($0, readiness.check($0)) }
    }

    func reset() {
        readiness = FileReadiness()
    }

    func forget(_ url: URL) {
        readiness.forget(url)
    }
}

protocol DownloadsPreferenceStore {
    func set(_ value: Any?, forKey defaultName: String)
    func stringArray(forKey defaultName: String) -> [String]?
}

extension UserDefaults: DownloadsPreferenceStore {}

struct IsolatedDownloadsPreferenceStore: DownloadsPreferenceStore {
    func set(_ value: Any?, forKey defaultName: String) {}
    func stringArray(forKey defaultName: String) -> [String]? { nil }
}

@MainActor
final class SandboxWatcher: ObservableObject {
    // Diagnostic counter is intentionally not published: filesystem events can arrive in bursts,
    // and the collapsed diagnostics row must not invalidate the entire Downloads screen per event.
    private(set) var events = 0
    @Published private(set) var lastCompletedDownload = "Пока нет"
    @Published private(set) var readinessStatus = "Ожидание загрузки"

    private var readinessTimer: DispatchSourceTimer?
    private var candidates: [URL: FileReadiness.Status] = [:]
    private let worker = DispatchQueue(
        label: "silowell.downloads.readiness",
        qos: .utility
    )
    private var isChecking = false
    private var generation = 0
    private var sortingFiles = Set<URL>()
    // One automatic attempt per discovered identity in this monitoring session.
    // A failed/no-op Engine result must never become a two-second retry loop.
    private var attemptedIdentifiers = Set<String>()
    private let downloadsDirectory: URL
    private let sorterScript: URL
    private let dataDirectory: URL
    private let projectRoot: URL
    private let runtimeContext: DownloadsRuntimeContext?
    private let preferences: DownloadsPreferenceStore
    let realDownloadsMode: Bool
    let allowsAutomaticSorting: Bool
    private let allowsIsolatedTestPaths: Bool
    private static let restoredFileIdentifiersLegacyKey = "tactra.sandbox.restoredFileIdentifiers"
    private let restoredFileIdentifiersKey: String
    private var restoredFileIdentifiers: Set<String>
    private var undoBaselineIdentifiers: Set<String> = []
    private var isUndoing = false
    private var activeSortProcess: Process?
    private(set) var sortLaunchCount = 0
    @Published private(set) var processingFilename: String?
    @Published private(set) var lastSortFailed = false
    @Published private(set) var lastSortError: String?
    @Published private(set) var sortingInProgress = false
    @Published private(set) var isMonitoring = false
    @Published private(set) var lastSortResult = "Автоматическая сортировка ещё не запускалась"

    @Published var automaticSortingEnabled = false {
        didSet {
            if realDownloadsMode && !allowsAutomaticSorting && automaticSortingEnabled {
                automaticSortingEnabled = false
                return
            }
            if !realDownloadsMode {
                preferences.set(
                    automaticSortingEnabled,
                    forKey: "silowell.sandbox.automaticSorting"
                )
            }
            if !automaticSortingEnabled {
                cancelSorting()
            }
        }
    }
    private let readinessWorker = ReadinessWorker()

    private var source: DispatchSourceFileSystemObject?
    private var previous: [String: (name: String, temporary: Bool)] = [:]
    private var enabledBaselineIdentifiers: Set<String> = []
    @Published var showExistingDownloadsOffer = false
    private var hasOfferedExistingDownloads = false

    var automaticSortingSafetyIssueKey: String? {
        realDownloadsMode && !allowsAutomaticSorting
            ? "downloads.automation.undoStateUnavailable"
            : nil
    }

    init(
        downloadsDirectory: URL? = nil,
        sorterScript: URL? = nil,
        dataDirectory: URL? = nil,
        projectRoot: URL? = nil,
        runtimeContext: DownloadsRuntimeContext? = nil,
        realDownloadsMode: Bool = false,
        allowsIsolatedTestPaths: Bool = false,
        preferences: DownloadsPreferenceStore = UserDefaults.standard,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        allowsAutomaticSorting: Bool? = nil
    ) {
        let project = projectRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Developer/SiloWell")
        let sandbox = project.appendingPathComponent("Tests/DownloadsSandbox")
        self.downloadsDirectory = downloadsDirectory
            ?? sandbox.appendingPathComponent("Downloads")
        self.sorterScript = sorterScript
            ?? Bundle.main.resourceURL?.appendingPathComponent("Engine/sort.py")
            ?? URL(fileURLWithPath: "/dev/null/Engine/sort.py")
        self.dataDirectory = dataDirectory ?? sandbox.appendingPathComponent("Data")
        self.projectRoot = project
        self.runtimeContext = runtimeContext
        self.realDownloadsMode = realDownloadsMode
        self.allowsAutomaticSorting = allowsAutomaticSorting ?? !realDownloadsMode
        self.allowsIsolatedTestPaths = allowsIsolatedTestPaths
        self.preferences = preferences
        self.restoredFileIdentifiersKey = UserDefaultsMigration.activeKey(
            forLegacyKey: Self.restoredFileIdentifiersLegacyKey,
            bundleIdentifier: bundleIdentifier
        )
        self.restoredFileIdentifiers = Set(
            preferences.stringArray(forKey: restoredFileIdentifiersKey) ?? []
        )
    }

    func isConfigured(for context: DownloadsRuntimeContext) -> Bool {
        downloadsDirectory.standardizedFileURL == context.downloadsDirectory.standardizedFileURL
            && dataDirectory.standardizedFileURL == context.dataDirectory.standardizedFileURL
            && sorterScript.standardizedFileURL == context.sorterScript.standardizedFileURL
            && !realDownloadsMode
    }

    private let temporaryExtensions: Set<String> = [
        "crdownload", "download", "part", "tmp"
    ]

    private func snapshot(_ directory: URL)
        -> [String: (name: String, temporary: Bool)] {
        var result: [String: (name: String, temporary: Bool)] = [:]

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileResourceIdentifierKey
        ]

        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )) ?? []

        for url in urls {
            if url.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                var appStat = stat()
                guard lstat(url.path, &appStat) == 0,
                      (appStat.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { continue }
                let identifier = (try? AppBundleInspector.snapshot(at: url).identifier)
                    ?? "\(appStat.st_dev):\(appStat.st_ino)"
                result["app:" + identifier] = (url.lastPathComponent, false)
                continue
            }
            var metadata = stat()
            guard lstat(url.path, &metadata) == 0,
                  (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let identifier = values.fileResourceIdentifier else { continue }
            let key = String(describing: identifier)
            result[key] = (url.lastPathComponent,
                           temporaryExtensions.contains(url.pathExtension.lowercased()))
        }

        return result
    }

    func start() {
        guard !realDownloadsMode || allowsAutomaticSorting else { return }
        guard source == nil else { return }

        let directory = downloadsDirectory
        let project = projectRoot
        if !realDownloadsMode {
            guard let context = try? DownloadsRuntimeContext.isolatedTest(
                projectRoot: project,
                sorterScript: sorterScript
            ) else { return }
            let sandboxRoot = project.appendingPathComponent("Tests/DownloadsSandbox", isDirectory: true).standardizedFileURL
            let fixtureParent = sandboxRoot.appendingPathComponent("Temp", isDirectory: true).standardizedFileURL
            let configuredDownloads = directory.standardizedFileURL
            let fixtureRoot = configuredDownloads.deletingLastPathComponent()
            let isSafeFixture = allowsIsolatedTestPaths
                && configuredDownloads.path.hasPrefix(fixtureParent.path + "/")
                && dataDirectory.standardizedFileURL == fixtureRoot.appendingPathComponent("Data", isDirectory: true).standardizedFileURL
                && sorterScript.standardizedFileURL == context.sorterScript.standardizedFileURL
                && configuredDownloads.resolvingSymlinksInPath().standardizedFileURL == configuredDownloads
                && dataDirectory.resolvingSymlinksInPath().standardizedFileURL == dataDirectory.standardizedFileURL
            guard isConfigured(for: context) || isSafeFixture else { return }
        }
        let sandboxDownloads = project
            .appendingPathComponent("Tests/DownloadsSandbox/Downloads")
            .standardizedFileURL
        let realDownloads = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true)
            .standardizedFileURL
        let fixtureParent = project.appendingPathComponent("Tests/DownloadsSandbox/Temp")
            .standardizedFileURL
        let configuredDownloads = directory.standardizedFileURL
        let isAllowedFixturePath = allowsIsolatedTestPaths
            && !realDownloadsMode
            && configuredDownloads.path.hasPrefix(fixtureParent.path + "/")
        guard (configuredDownloads == (realDownloadsMode ? realDownloads : sandboxDownloads)
                || isAllowedFixturePath),
              let directoryValues = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              directoryValues.isDirectory == true,
              directoryValues.isSymbolicLink != true
        else { return }

        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }

        previous = snapshot(directory)
        enabledBaselineIdentifiers = Set(previous.keys)
        if previous.values.contains(where: { !$0.temporary }) && !hasOfferedExistingDownloads {
            hasOfferedExistingDownloads = true
            showExistingDownloadsOffer = true
        }

        let watcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )

        let reconcile: () -> Void = { [weak self] in
            guard let self else { return }

            self.events += 1
            let current = self.snapshot(directory)

            for (identifier, item) in current {
                let old = self.previous[identifier]
                let completedRename = old.map {
                    $0.temporary && !item.temporary && $0.name != item.name
                } ?? false
                let newCompletedFile = old == nil && !item.temporary
                if completedRename || newCompletedFile {
                    self.lastCompletedDownload = item.name
                    let url = directory.appendingPathComponent(item.name)
                    if !self.enabledBaselineIdentifiers.contains(identifier),
                       !self.isUndoing,
                       let identifier = self.fileIdentifier(for: url),
                       !self.restoredFileIdentifiers.contains(identifier) {
                        self.observeCandidate(url)
                    }
                }
            }

            self.previous = current
            self.pruneRestoredIdentifiers(keeping: Set(current.keys))
        }

        watcher.setEventHandler(handler: reconcile)
        watcher.setCancelHandler {
            close(fd)
        }

        source = watcher
        watcher.resume()
        isMonitoring = true
        // A new, explicitly enabled monitoring session starts a fresh error interval.
        lastSortFailed = false
        lastSortError = nil
        // Catch arrivals between the baseline snapshot and event registration.
        reconcile()
    }

    private func observeCandidate(_ url: URL) {
        guard let identifier = fileIdentifier(for: url),
              !attemptedIdentifiers.contains(identifier) else { return }
        guard candidates[url] == nil else { return }

        candidates[url] = .observing
        updateReadinessStatus()

        guard readinessTimer == nil else { return }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 2)

        timer.setEventHandler { [weak self] in
            self?.checkCandidates()
        }

        readinessTimer = timer
        timer.resume()
    }

    private func checkCandidates() {
        guard !isChecking, !candidates.isEmpty else { return }

        isChecking = true
        let urls = Array(candidates.keys)
        let currentGeneration = generation

        let checker = readinessWorker
        worker.async { [weak self] in
            let results = checker.check(urls)

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }

                guard self.generation == currentGeneration else {
                    return
                }

                for (url, status) in results {
                    guard self.candidates[url] != nil else { continue }

                    if status == .unavailable {
                        self.candidates.removeValue(forKey: url)
                        self.sortingFiles.remove(url)
                    } else {
                        self.candidates[url] = status

                        if status == .readyCandidate,
                           self.automaticSortingEnabled,
                           !self.isUndoing,
                           let identifier = self.fileIdentifier(for: url),
                           !self.restoredFileIdentifiers.contains(identifier) {
                            self.sortSandboxFile(url)
                        }
                    }
                }

                self.updateReadinessStatus()
                self.isChecking = false

                if self.candidates.isEmpty {
                    self.readinessTimer?.cancel()
                    self.readinessTimer = nil
                }
            }
        }
    }

    private func sortSandboxFile(_ url: URL) {
        let downloads = downloadsDirectory
        let script = sorterScript
        let project = projectRoot
        let expectedDirectory = realDownloadsMode
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
            : project.appendingPathComponent("Tests/DownloadsSandbox/Downloads")
        let fixtureParent = project.appendingPathComponent("Tests/DownloadsSandbox/Temp")
            .standardizedFileURL
        let configuredDownloads = downloads.standardizedFileURL
        let allowedIsolatedFixture = allowsIsolatedTestPaths
            && !realDownloadsMode
            && configuredDownloads.path.hasPrefix(fixtureParent.path + "/")
        let isExplicitlyEnabledRealMode = realDownloadsMode && automaticSortingEnabled && source != nil

        // Сортировка разрешена только в проектной песочнице или после ручного включения реального режима.
        guard url.deletingLastPathComponent().standardizedFileURL
                == downloads.standardizedFileURL,
              (!realDownloadsMode || allowsAutomaticSorting),
              (configuredDownloads == expectedDirectory.standardizedFileURL || allowedIsolatedFixture),
              (!realDownloadsMode || isExplicitlyEnabledRealMode),
              !url.lastPathComponent.hasPrefix("."),
              FileManager.default.fileExists(atPath: script.path),
              activeSortProcess == nil,
              isMonitoring,
              !sortingFiles.contains(url),
              automaticSortingEnabled
        else { return }

        // Проверяем обычный файл или валидный .app пакет.
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileResourceIdentifierKey
        ]
        let isAppBundle = url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
        let expectedIdentifier: String
        let expectedFileID: String
        if isAppBundle {
            guard let app = try? AppBundleInspector.snapshot(at: url) else { return }
            expectedIdentifier = "app:" + app.identifier
            expectedFileID = app.identifier
        } else {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let identifier = values.fileResourceIdentifier else { return }
            var fileStat = stat()
            guard lstat(url.path, &fileStat) == 0,
                  (fileStat.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { return }
            expectedIdentifier = String(describing: identifier)
            expectedFileID = "\(fileStat.st_dev):\(fileStat.st_ino)"
        }
        guard !attemptedIdentifiers.contains(expectedIdentifier) else { return }

        sortingFiles.insert(url)

        let filename = url.lastPathComponent
        let activeDownloads = downloads
        let stillSame: Bool
        if isAppBundle {
            stillSame = (try? AppBundleInspector.snapshot(at: url).identifier) == expectedFileID
        } else {
            stillSame = (try? url.resourceValues(forKeys: keys).fileResourceIdentifier)
                .map(String.init(describing:)) == expectedIdentifier
        }
        guard stillSame else {
            sortingFiles.remove(url)
            return
        }

        let sandboxContext = realDownloadsMode
            ? nil
            : try? DownloadsRuntimeContext.isolatedTest(projectRoot: project, sorterScript: script)
        let regularContext = realDownloadsMode ? runtimeContext : nil
        let sandboxRoot = project.appendingPathComponent("Tests/DownloadsSandbox", isDirectory: true).standardizedFileURL
        let configuredTempParent = sandboxRoot.appendingPathComponent("Temp", isDirectory: true).standardizedFileURL
        let activePath = activeDownloads.standardizedFileURL
        let configuredFixtureRoot = activePath.deletingLastPathComponent()
        let isSafeFixture = allowsIsolatedTestPaths
            && activePath.path.hasPrefix(configuredTempParent.path + "/")
            && dataDirectory.standardizedFileURL == configuredFixtureRoot.appendingPathComponent("Data", isDirectory: true).standardizedFileURL
            && activePath.resolvingSymlinksInPath().standardizedFileURL == activePath
            && dataDirectory.resolvingSymlinksInPath().standardizedFileURL == dataDirectory.standardizedFileURL
        let client: SortEngineClient
        if realDownloadsMode {
            guard let regularContext,
                  !regularContext.isIsolatedTest,
                  activePath == regularContext.downloadsDirectory.standardizedFileURL,
                  dataDirectory.standardizedFileURL == regularContext.dataDirectory.standardizedFileURL,
                  script.standardizedFileURL == regularContext.sorterScript.standardizedFileURL,
                  let routedClient = SortEngineClient.automaticSortClient(
                    context: regularContext,
                    downloadsDirectory: activeDownloads,
                    dataDirectory: dataDirectory,
                    sorterScript: script
                  ) else {
                sortingFiles.remove(url)
                lastSortResult = "Сортировка отклонена: путь реального режима не совпадает с настроенным корнем."
                lastSortFailed = true
                lastSortError = lastSortResult
                return
            }
            client = routedClient
        } else {
            guard let sandboxContext,
                  activePath == sandboxContext.downloadsDirectory.standardizedFileURL || isSafeFixture else {
                sortingFiles.remove(url)
                lastSortResult = "Сортировка отклонена: тестовая песочница имеет небезопасный путь."
                lastSortFailed = true
                lastSortError = lastSortResult
                return
            }
            if activePath == sandboxContext.downloadsDirectory.standardizedFileURL,
               let routedClient = SortEngineClient.automaticSortClient(
                    context: sandboxContext,
                    downloadsDirectory: activeDownloads,
                    dataDirectory: dataDirectory,
                    sorterScript: script
               ) {
                client = routedClient
            } else {
                var environment = ProcessInfo.processInfo.environment
                environment["TMPDIR"] = sandboxContext.temporaryDirectory.path
                client = SortEngineClient(
                    scriptURL: script,
                    downloadsDirectory: activeDownloads,
                    dataDirectory: dataDirectory,
                    baseEnvironment: environment
                )
            }
        }
        let process = client.makeProcess(arguments: [
            "--file", filename,
            "--expected-file-id", expectedFileID
        ])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output

        // Consume the candidate before launching. A different file arriving at the
        // same path can still be queued while this process is running.
        attemptedIdentifiers.insert(expectedIdentifier)
        candidates.removeValue(forKey: url)
        let checker = readinessWorker
        worker.async { checker.forget(url) }
        do {
            try process.run()
            sortLaunchCount += 1
            activeSortProcess = process
            processingFilename = filename
            sortingInProgress = true
            lastSortResult = "Сортировка файла «\(filename)» выполняется…"
        } catch {
            sortingFiles.remove(url)
            lastSortFailed = true
            lastSortResult = "Ошибка запуска сортировки: \(error.localizedDescription)"
            lastSortError = lastSortResult
            return
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                self.sortingFiles.remove(url)
                if self.activeSortProcess === process {
                    self.activeSortProcess = nil
                    self.processingFilename = nil
                    self.sortingInProgress = false
                }
                if process.terminationReason == .uncaughtSignal {
                    self.lastSortResult = "Сортировка остановлена. " + text
                    self.lastSortFailed = true
                    self.lastSortError = self.lastSortResult
                } else if process.terminationStatus != 0 {
                    if text.hasPrefix("Повторная сортировка пропущена: файл ранее возвращён вручную — ") {
                        self.lastSortResult = text
                        self.lastSortFailed = false
                    } else {
                        self.lastSortResult = "Ошибка сортировки: " + (text.isEmpty ? "код \(process.terminationStatus)" : text)
                        self.lastSortFailed = true
                        self.lastSortError = self.lastSortResult
                    }
                } else {
                    self.lastSortResult = text.isEmpty ? "Файл обработан." : text
                }
                // Drain other downloads, including a replacement at the same path.
                if self.isMonitoring && self.automaticSortingEnabled { self.checkCandidates() }
            }
        }
    }

    func cancelSorting() {
        guard let process = activeSortProcess, process.isRunning else { return }
        process.terminate()
    }

    func beginUndo() {
        guard !isUndoing else { return }
        isUndoing = true
        undoBaselineIdentifiers = Set(snapshot(downloadsDirectory).keys)
    }

    func finishUndo() {
        guard isUndoing else { return }
        let current = snapshot(downloadsDirectory)
        let restored = Set(current.keys).subtracting(undoBaselineIdentifiers)
        restoredFileIdentifiers.formUnion(restored)
        preferences.set(
            Array(restoredFileIdentifiers),
            forKey: restoredFileIdentifiersKey
        )
        previous = current
        isUndoing = false
        undoBaselineIdentifiers.removeAll()

        for (identifier, item) in current where restored.contains(identifier) {
            candidates.removeValue(
                forKey: downloadsDirectory.appendingPathComponent(item.name)
            )
        }
        updateReadinessStatus()
    }

    private func fileIdentifier(for url: URL) -> String? {
        if url.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
           let app = try? AppBundleInspector.snapshot(at: url) {
            return "app:" + app.identifier
        }
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let values = try? url.resourceValues(forKeys: keys),
              let identifier = values.fileResourceIdentifier else { return nil }
        return String(describing: identifier)
    }

    private func pruneRestoredIdentifiers(keeping current: Set<String>) {
        let remaining = restoredFileIdentifiers.intersection(current)
        guard remaining != restoredFileIdentifiers else { return }
        restoredFileIdentifiers = remaining
        preferences.set(
            Array(remaining),
            forKey: restoredFileIdentifiersKey
        )
    }

    private func updateReadinessStatus() {
        let checking = candidates.values.filter {
            $0 == .observing || $0 == .stabilizing
        }.count

        let stable = candidates.values.filter {
            $0 == .readyCandidate
        }.count

        if candidates.isEmpty {
            readinessStatus = "Ожидание загрузки"
        } else {
            readinessStatus = "Проверяется: \(checking) · Готовы к проверке перед сортировкой: \(stable)"
        }
    }

    func stop() {
        cancelSorting()
        readinessTimer?.cancel()
        readinessTimer = nil

        generation += 1
        isChecking = false

        let checker = readinessWorker
        worker.async {
            checker.reset()
        }

        candidates.removeAll()
        readinessStatus = "Ожидание загрузки"

        source?.cancel()
        source = nil
        isMonitoring = false
        previous = [:]
        enabledBaselineIdentifiers.removeAll()
        attemptedIdentifiers.removeAll()
    }
}

struct DownloadsCategory: Decodable, Identifiable {
    let name: String

    var id: String { name }

    static let managed: [DownloadsCategory] = {
        guard let url = Bundle.module.url(forResource: "managed_categories", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let names = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return names.map(DownloadsCategory.init(name:))
    }()

    var symbol: String {
        switch name {
        case "Документы": return "doc.text"
        case "Изображения": return "photo"
        case "Видео": return "film"
        case "Аудио": return "waveform"
        case "Архивы": return "archivebox"
        case "Программы": return "app.dashed"
        case "Торренты": return "arrow.down.to.line.compact"
        case "Код": return "chevron.left.forwardslash.chevron.right"
        default: return "folder"
        }
    }

    var tint: Color {
        switch name {
        case "Документы": return .blue
        case "Изображения": return .purple
        case "Видео": return .pink
        case "Аудио": return .teal
        case "Архивы": return .orange
        case "Программы": return .indigo
        case "Торренты": return .cyan
        case "Код": return .green
        default: return .secondary
        }
    }
}

struct CategoryPulse {
    let id = UUID()
    let category: String
    let symbol: String
}

enum DownloadsPresentation {
    static func confirmedMove(from output: String, categories: [DownloadsCategory]) -> CategoryPulse? {
        guard let line = output.split(whereSeparator: \.isNewline).first,
              line.hasPrefix("Перемещено:"),
              let arrow = line.range(of: "→") else { return nil }
        let destination = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let category = destination.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init),
              categories.contains(where: { $0.name == category }) else { return nil }
        let filename = String(line[..<arrow.lowerBound])
            .replacingOccurrences(of: "Перемещено:", with: "")
            .trimmingCharacters(in: .whitespaces)
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        let symbol: String
        switch ext {
        case "pdf": symbol = "doc.richtext"
        case "jpg", "jpeg", "png", "gif", "heic", "webp": symbol = "photo"
        case "mp4", "mov", "m4v", "avi": symbol = "film"
        case "mp3", "m4a", "wav", "aac": symbol = "waveform"
        case "zip", "7z", "rar", "tar", "gz": symbol = "archivebox"
        case "swift", "py", "js", "ts", "json", "html", "css": symbol = "chevron.left.forwardslash.chevron.right"
        case "app", "dmg", "pkg": symbol = "app.dashed"
        default: symbol = "doc"
        }
        return CategoryPulse(category: category, symbol: symbol)
    }
}

@MainActor
enum DownloadsWatcherLifecycle {
    static func livePreferenceStore(
        context: DownloadsRuntimeContext,
        regularStore: DownloadsPreferenceStore
    ) -> DownloadsPreferenceStore {
        context.isIsolatedTest ? IsolatedDownloadsPreferenceStore() : regularStore
    }

}

private struct IndependentHistoryAction: Equatable {
    enum Axis { case name, location }
    let operationID: String
    let axis: Axis
}

private struct IndependentHistoryCard: View {
    let item: IndependentHistoryCardItem
    let status: String?
    let activeAxis: IndependentHistoryAction.Axis?
    let actionInProgress: Bool
    let onAction: (String) -> Void
    let onManualRename: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @State private var isHovered = false
    @State private var isExpanded = false
    @State private var manualNameInput = ""
    @State private var isShowingManualRename = false

    private var displayedStatus: String? {
        switch activeAxis {
        case .name: return "Переименование…"
        case .location: return "Перемещение…"
        case nil: return status
        }
    }
    private var statusIsError: Bool { status?.hasPrefix("Ошибка") == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                fileIcon
                VStack(alignment: .leading, spacing: 3) {
                    fileName
                    locationLabel
                    if let reasonKey = item.classificationReasonKey {
                        Text(SiloWellLocalization.text(reasonKey, locale: locale))
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                expandButton
            }
            .padding(.horizontal, 9)
            .padding(.top, 7)
            HStack(spacing: 6) { Spacer(minLength: 0); actionButtons }
                .padding(.horizontal, 9)
                .padding(.top, 3)
                .padding(.bottom, 7)
            if activeAxis == nil, let status, statusIsError {
                statusLine(status).padding(.horizontal, 12).padding(.bottom, 7)
            }
            if isExpanded {
                Divider().padding(.horizontal, 10)
                expandedDetails.padding(.horizontal, 12).padding(.vertical, 8)
                    .transition(.opacity)
            }
        }
        .background(isHovered ? Color.accentColor.opacity(0.075) : Color.primary.opacity(0.025),
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.accentColor.opacity(isHovered ? 0.38 : 0.12), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isExpanded)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(format: SiloWellLocalization.text("file.location.accessibility", locale: locale), locale: locale, item.name, SiloWellLocalization.categoryName(for: item.currentLocationTitle, locale: locale)))
        .alert("Переименовать файл", isPresented: $isShowingManualRename) {
            TextField("Новое имя файла", text: $manualNameInput)
            Button("Отмена", role: .cancel) {}
            Button("Переименовать") { onManualRename(manualNameInput) }
        } message: {
            Text("Введите имя без пути. Расширение файла будет сохранено.")
        }
    }

    private var fileIcon: some View {
        Image(systemName: Self.symbol(for: item.name))
            .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.accentColor)
            .frame(width: 18).accessibilityHidden(true)
    }

    private var fileName: some View {
        Text(item.name).font(.system(.subheadline, weight: .medium))
            .lineLimit(SortHistoryFilenameLayout.maximumLines)
            .truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .help(item.currentPath)
            .accessibilityLabel("Текущее имя файла: \(item.name). Полный путь: \(item.currentPath)")
            .layoutPriority(1)
    }

    private var locationLabel: some View {
        Label(SiloWellLocalization.categoryName(for: item.currentLocationTitle, locale: locale), systemImage: item.isCategorized ? "folder" : "arrow.down.to.line")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("Текущий путь: \(item.currentPath)")
            .accessibilityLabel(String(format: SiloWellLocalization.text("folder.path.accessibility", locale: locale), locale: locale, SiloWellLocalization.categoryName(for: item.currentLocationTitle, locale: locale), item.currentPath))
    }

    private var actionButtons: some View {
        HStack(spacing: 5) {
            actionButton(title: item.nameActionTitle,
                         accessibilityTitle: item.nameActionAccessibilityTitle, reason: item.nameUnavailableMessage,
                         available: item.nameActionVisible, axis: "name")
            actionButton(title: item.locationActionTitle,
                         accessibilityTitle: item.locationActionAccessibilityTitle, reason: item.locationUnavailableMessage,
                         available: item.locationActionVisible, axis: "location")
        }
    }

    private var expandButton: some View {
        Button { isExpanded.toggle() } label: {
            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                .font(.caption.weight(.semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable()
        .help(isExpanded ? "Скрыть подробности" : "Показать подробности файла")
        .accessibilityLabel(isExpanded ? "Скрыть подробности файла" : "Показать подробности файла")
        .accessibilityHint("Показывает исходное и предложенное имя и состояние действий")
    }

    private var expandedDetails: some View {
        VStack(alignment: .leading, spacing: 5) {
            detailLine("Текущее имя", item.name)
            detailLine("Полный путь", item.currentPath)
            detailLine("Исходное имя", item.originalName)
            detailLine("Новое имя", item.renamedName)
            if !item.manualName.isEmpty { detailLine("Ручное имя", item.manualName) }
            if !item.nameActionVisible { unavailableLine(item.nameUnavailableMessage, axis: "name") }
            if !item.locationActionVisible { unavailableLine(item.locationUnavailableMessage, axis: "location") }
            if let displayedStatus, !displayedStatus.isEmpty,
               activeAxis != nil || !statusIsError {
                statusLine(displayedStatus)
            }
            if !item.fileExists {
                Label("Файл отсутствует или изменён; действия заблокированы", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityLabel("Подробности файла")
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(SiloWellLocalization.message(label, locale: locale) + ":").foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption).accessibilityElement(children: .combine)
    }

    private func unavailableLine(_ reason: String, axis: String) -> some View {
        Label(SiloWellLocalization.message(reason.isEmpty ? (axis == "name" ? "Имя не менялось" : "Расположение не менялось") : reason, locale: locale),
              systemImage: reason.hasPrefix("Целевой путь занят") || reason.contains("изменились")
                ? "exclamationmark.circle" : "minus.circle")
            .font(.caption)
            .foregroundStyle(reason.hasPrefix("Целевой путь занят") || reason.contains("изменились") ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func statusLine(_ value: String) -> some View {
        HStack(spacing: 6) {
            if activeAxis != nil {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            } else if statusIsError {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityHidden(true)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Text(SiloWellLocalization.message(value, locale: locale)).foregroundStyle(statusIsError ? Color.red : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption).accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder
    private func actionButton(title: String, accessibilityTitle: String, reason: String, available: Bool, axis: String) -> some View {
        if available {
            Button {
                if axis == "name", item.needsManualName {
                    manualNameInput = ""
                    isShowingManualRename = true
                } else {
                    onAction(axis)
                }
            } label: {
                HStack(spacing: 4) {
                    if activeAxis == (axis == "name" ? .name : .location) {
                        ProgressView().controlSize(.mini).accessibilityHidden(true)
                    } else {
                        Image(systemName: axis == "name" ? "textformat" : "folder").accessibilityHidden(true)
                    }
                    Text(SiloWellLocalization.message(title, locale: locale)).lineLimit(1)
                }
                .padding(.horizontal, 7).frame(minHeight: 25).contentShape(Rectangle())
            }
            .buttonStyle(.bordered).controlSize(.small).disabled(actionInProgress).focusable()
            .help(String(format: SiloWellLocalization.text("action.help.path", locale: locale), locale: locale, SiloWellLocalization.message(accessibilityTitle, locale: locale), item.currentPath))
            .accessibilityLabel(SiloWellLocalization.message(accessibilityTitle, locale: locale))
            .accessibilityHint("Выполняет действие только для файла \(item.name)")
        } else {
            Button {} label: {
                HStack(spacing: 4) {
                    Image(systemName: axis == "name" ? "textformat" : "folder").accessibilityHidden(true)
                    Text(axis == "name" ? item.nameActionInactiveTitle : item.locationActionInactiveTitle).lineLimit(1)
                }
                .padding(.horizontal, 7).frame(minHeight: 25).contentShape(Rectangle())
            }
            .buttonStyle(.bordered).controlSize(.small).disabled(true).focusable()
            .help("\(reason) · \(item.currentPath)")
            .accessibilityLabel(SiloWellLocalization.message(reason.isEmpty ? title : reason, locale: locale))
        }
    }

    private static func symbol(for name: String) -> String {
        switch URL(fileURLWithPath: name).pathExtension.lowercased() {
        case "pdf": "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "heic": "photo"
        case "mp4", "mov", "m4v": "film"
        case "zip", "7z", "rar", "tar", "gz": "archivebox"
        case "app", "dmg", "pkg": "app.dashed"
        case "swift", "py", "js", "ts", "json", "html", "css": "chevron.left.forwardslash.chevron.right"
        default: "doc"
        }
    }
}

struct DownloadsView: View {
    @Environment(\.openWindow) private var openWindow
    let context: DownloadsRuntimeContext
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var appearanceSettings: AppearanceSettings
    @State private var categoryStatistics: [String: DownloadsCategoryFileStatistics] = [:]
    @State private var isRefreshingCategoryStatistics = false
    @State private var categoryStatisticsRefreshID = UUID()
    @State private var duplicateGroups: [DuplicateFileGroup] = []
    @State private var duplicateScanSummary: String?
    @State private var isScanningForDuplicates = false
    @State private var liveSortHistory: [SortHistoryItem] = []
    @State private var sandboxSortHistory: [SortHistoryItem] = []
    @State private var liveSortHistorySizes: [String: Int64] = [:]
    @State private var sandboxSortHistorySizes: [String: Int64] = [:]
    @State private var independentSandboxHistory: [SandboxIndependentHistoryItem] = []
    @State private var independentSandboxHistoryError: String?
    @State private var independentSandboxStatuses: [String: String] = [:]
    @State private var activeIndependentAction: IndependentHistoryAction?
    @State private var isSandboxSectionExpanded = false
    @State private var isDiagnosticsExpanded = false
    @State private var disclosureState = DownloadsDisclosureState()
    @State private var historyErrors: [String: String] = [:]
    @State private var previewText = ""
    @State private var resultTitle = "Предпросмотр сортировки"
    @State private var showingPreview = false
    @State private var activeOperation: Process?
    @State private var operationInProgress = false
    @State private var categoryPulse: CategoryPulse?
    @State private var categoryPulseArrived = false
    @State private var showingClearHistoryConfirmation = false
    @State private var historyOrder: SortHistoryOrder = .newestFirst

    private let categories = DownloadsCategory.managed
    private var sortHistorySource: SortHistorySource {
        DownloadsPrimarySection.sortHistorySource(isTestMode: context.isIsolatedTest)
    }

    @ObservedObject private var sandboxWatcher: SandboxWatcher
    @ObservedObject private var liveDownloadsWatcher: SandboxWatcher

    init(context: DownloadsRuntimeContext, appState: DownloadsApplicationState) {
        self.context = context
        guard let sandboxWatcher = appState.sandboxWatcher,
              let liveDownloadsWatcher = appState.liveDownloadsWatcher else {
            preconditionFailure("A valid app state must provide Downloads watchers")
        }
        _sandboxWatcher = ObservedObject(wrappedValue: sandboxWatcher)
        _liveDownloadsWatcher = ObservedObject(wrappedValue: liveDownloadsWatcher)
    }

    static func engineContext(for context: DownloadsRuntimeContext, realMode: Bool) -> DownloadsRuntimeContext? {
        if realMode {
            guard !context.isIsolatedTest else { return nil }
            return context
        }
        if context.isIsolatedTest { return context }
        return try? DownloadsRuntimeContext.isolatedTest(
            projectRoot: context.projectRoot,
            sorterScript: context.sorterScript
        )
    }

    var body: some View {
        let bodySignpost = OSSignpostID(log: DownloadsUISignposts.log)
        os_signpost(.begin, log: DownloadsUISignposts.log, name: "Downloads body", signpostID: bodySignpost)
        defer { os_signpost(.end, log: DownloadsUISignposts.log, name: "Downloads body", signpostID: bodySignpost) }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if context.isIsolatedTest { testModeBanner }
                overviewHeader
                ForEach(DownloadsPrimarySection.allCases, id: \.self) { section in
                    switch section {
                    case .automation:
                        automationCard
                    case .categories:
                        categoriesSection
                    case .duplicates:
                        duplicatesSection
                    case .history:
                        if DownloadsPrimarySection.historyContent(isTestMode: context.isIsolatedTest) == .independentUndoRedo {
                            independentUndoRedoSection
                        }
                        historySection(
                            title: "История сортировки",
                            entries: sortHistorySource == .sandbox ? sandboxSortHistory : liveSortHistory,
                            fileSizes: sortHistorySource == .sandbox ? sandboxSortHistorySizes : liveSortHistorySizes,
                            realMode: sortHistorySource == .live
                        )
                    }
                }

                testToolsSection
                diagnosticsSection
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.clear)
        .navigationTitle("Downloads")
        .modifier(ExistingDownloadsOffer(watcher: activeWatcher))
        .onReceive(NotificationCenter.default.publisher(for: .existingDownloadsFinished)) { _ in
            refreshCategoryStatistics()
            refreshHistory(realMode: !context.isIsolatedTest)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    refreshCategoryStatistics()
                    duplicateGroups = []
                    duplicateScanSummary = nil
                    refreshHistory(realMode: context.isIsolatedTest ? false : true)
                } label: {
                    Label("Обновить", systemImage: "arrow.clockwise")
                }
                .help("Обновить список и историю")
            }
        }
        .onAppear {
            refreshCategoryStatistics()
            if context.isIsolatedTest {
                if sandboxWatcher.automaticSortingEnabled { sandboxWatcher.start() }
            } else {
                if liveDownloadsWatcher.automaticSortingEnabled { liveDownloadsWatcher.start() }
                refreshHistory(realMode: true)
            }
            refreshHistory(realMode: false)
            if context.isIsolatedTest { refreshIndependentSandboxHistory() }
        }
        .onChange(of: liveDownloadsWatcher.sortingInProgress) { inProgress in
            if !inProgress { refreshHistory(realMode: true); refreshCategoryStatistics() }
        }
        .onChange(of: sandboxWatcher.sortingInProgress) { inProgress in
            if !inProgress {
                refreshHistory(realMode: false)
                refreshIndependentSandboxHistory()
                refreshCategoryStatistics()
            }
        }
        .onChange(of: liveDownloadsWatcher.lastSortResult) { value in
            if !context.isIsolatedTest { celebrateSuccessfulMove(in: value) }
        }
        .onChange(of: sandboxWatcher.lastSortResult) { value in
            if context.isIsolatedTest { celebrateSuccessfulMove(in: value) }
        }
        .sheet(isPresented: $showingPreview) {
            VStack(alignment: .leading, spacing: 16) {
                Text(SiloWellLocalization.message(resultTitle, locale: locale)).font(.title2.bold())
                ScrollView {
                    Text(SiloWellLocalization.message(previewText.isEmpty ? "Нет данных предпросмотра" : previewText, locale: locale))
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                HStack {
                    Spacer()
                    Button("Закрыть") { showingPreview = false }
                }
            }
            .padding(20)
            .frame(minWidth: 420, minHeight: 300)
        }
    }

    private var testModeBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark.shield.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Тестовый режим активен").font(.headline)
                    Text("ИЗОЛИРОВАНО")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(.orange)
                }
                Text("Все чтения и изменения файлов направлены в песочницу.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text(context.downloadsDirectory.path)
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.orange.opacity(0.20), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private var overviewHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(context.isIsolatedTest ? "Загрузки в песочнице" : "Ваши загрузки")
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                Circle()
                    .fill(appearanceSettings.palette.secondary)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
            Text(statusSummary)
                .font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1)
                .help(statusSummary)
                .accessibilityAddTraits(.updatesFrequently)
        }
        .padding(.top, 2)
    }

    private var statusSummary: String {
        let watcher = activeWatcher
        if watcher.sortingInProgress { return SiloWellLocalization.text("downloads.status.moving", locale: locale) }
        if watcher.automaticSortingEnabled && !watcher.isMonitoring {
            return SiloWellLocalization.text("downloads.status.monitorFailed", locale: locale)
        }
        if watcher.isMonitoring { return SiloWellLocalization.text("downloads.status.monitoring", locale: locale) }
        if isRefreshingCategoryStatistics { return SiloWellLocalization.text("downloads.status.refreshing", locale: locale) }
        return SiloWellLocalization.text("downloads.status.ready", locale: locale)
    }

    private var activeWatcher: SandboxWatcher {
        context.isIsolatedTest ? sandboxWatcher : liveDownloadsWatcher
    }

    private var automationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(SiloWellLocalization.text("existing.title", locale: locale)) {
                openWindow(id: "existing-downloads")
            }
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: activeWatcher.isMonitoring ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.title2).foregroundStyle(activeWatcher.isMonitoring ? Color.accentColor : Color.secondary)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Автосортировка новых загрузок").font(.headline)
                    Text("Существующие файлы не затрагиваются.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("Автосортировка", isOn: Binding(
                    get: { activeWatcher.automaticSortingEnabled },
                    set: { setAutomaticSorting($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(activeWatcher.automaticSortingSafetyIssueKey != nil)
                .help(activeWatcher.automaticSortingSafetyIssueKey.map { SiloWellLocalization.text($0, locale: locale) } ?? "")
                .accessibilityLabel("Автоматически сортировать новые завершённые загрузки")
            }
            HStack(spacing: 7) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(automationStatus)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(activeWatcher.lastSortFailed ? (activeWatcher.lastSortError ?? activeWatcher.lastSortResult) : automationStatus)
                Spacer(minLength: 0)
                ZStack {
                    Color.clear
                    if activeWatcher.sortingInProgress {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel("Сортировка выполняется")
                    }
                }
                .frame(width: 20, height: 20)
            }
            .frame(height: 20)
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.primary.opacity(0.06), lineWidth: 1))
    }

    private var automationStatus: String {
        if let issue = activeWatcher.automaticSortingSafetyIssueKey {
            return SiloWellLocalization.text(issue, locale: locale)
        }
        if activeWatcher.sortingInProgress, let filename = activeWatcher.processingFilename {
            return String(format: SiloWellLocalization.text("downloads.automation.sorting", locale: locale), locale: locale, filename)
        }
        if activeWatcher.lastSortFailed { return SiloWellLocalization.text("downloads.automation.sortError", locale: locale) }
        if activeWatcher.isMonitoring { return SiloWellLocalization.text("downloads.automation.on", locale: locale) }
        if activeWatcher.automaticSortingEnabled { return SiloWellLocalization.text("downloads.automation.failed", locale: locale) }
        return SiloWellLocalization.text("downloads.automation.off", locale: locale)
    }

    private var statusColor: Color {
        if activeWatcher.automaticSortingSafetyIssueKey != nil { return .orange }
        if activeWatcher.sortingInProgress { return .blue }
        if activeWatcher.lastSortFailed { return .orange }
        if activeWatcher.isMonitoring { return .green }
        if activeWatcher.automaticSortingEnabled { return .orange }
        return .secondary
    }

    private var categoriesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("Категории", subtitle: "Папки назначения сортировки")
            if categories.isEmpty {
                emptyState(
                    symbol: "exclamationmark.triangle",
                    title: "Категории недоступны",
                    detail: "Не удалось загрузить список управляемых категорий."
                )
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 96), spacing: 10), count: 3), spacing: 10) {
                    ForEach(categories) { category in
                        categoryCard(category)
                    }
                }
            }
        }
    }

    private func categoryCard(_ category: DownloadsCategory) -> some View {
        let statistics = categoryStatistics[category.name] ?? DownloadsCategoryFileStatistics(fileCount: 0, totalBytes: 0)
        return DownloadsCategoryCard(
            category: category,
            statistics: statistics.summary(locale: locale),
            isCelebrating: categoryPulse?.category == category.name,
            pulseSymbol: categoryPulse?.symbol ?? "doc",
            pulseArrived: categoryPulseArrived,
            locale: locale,
            onOpen: { openCategory(category) }
        )
    }

    private var duplicatesSection: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { disclosureState.duplicatesExpanded },
            set: { disclosureState.duplicatesExpanded = $0 }
        )) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "doc.on.doc.magnifyingglass")
                        .font(.title3).foregroundStyle(.secondary).frame(width: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Поиск совпадающего содержимого").font(.subheadline.weight(.medium))
                        Text("Только чтение · ничего не удаляет и не перемещает")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button { scanForDuplicates() } label: {
                        if isScanningForDuplicates { ProgressView().controlSize(.small) }
                        else { Text("Проверить") }
                    }
                    .disabled(isScanningForDuplicates)
                    .accessibilityLabel("Найти дубликаты в этой папке")
                }
                if let duplicateScanSummary {
                    Text(SiloWellLocalization.message(duplicateScanSummary, locale: locale)).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(duplicateGroups.enumerated()), id: \.element.id) { index, group in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(String(format: SiloWellLocalization.text("duplicates.group", locale: locale), locale: locale, index + 1, SiloWellLocalization.bytes(group.size, locale: locale)))
                            .font(.subheadline.weight(.semibold))
                        ForEach(group.files, id: \.self) { file in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text(file.deletingLastPathComponent().path).font(.caption2).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.primary.opacity(0.06), lineWidth: 1))
            .padding(.top, 8)
        } label: {
            sectionHeading("Дубликаты", subtitle: "Безопасное сравнение без изменений файлов")
        }
        .disclosureGroupStyle(.automatic)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: disclosureState.duplicatesExpanded)
    }

    private var testToolsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup(isExpanded: $isSandboxSectionExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(context.isIsolatedTest
                         ? "Предпросмотр, применение, история и Undo работают только в этой песочнице."
                         : "Инструменты и история относятся только к тестовой песочнице.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !context.isIsolatedTest {
                        Toggle("Автосортировка новых файлов в тестовой песочнице", isOn: Binding(
                            get: { sandboxWatcher.automaticSortingEnabled },
                            set: { setAutomaticSorting($0, for: sandboxWatcher) }
                        )).toggleStyle(.switch)
                    }
                    HStack(spacing: 8) {
                        Button { showSortPreview() } label: { Label("Предпросмотр", systemImage: "list.bullet.rectangle") }
                            .disabled(operationInProgress)
                        Button { runSandboxSort() } label: { Label("Применить", systemImage: "play.circle") }
                            .disabled(operationInProgress)
                        Button { undoSandboxSort() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                            .disabled(operationInProgress)
                    }.controlSize(.small)
                    if operationInProgress {
                        Button { cancelSandboxOperation() } label: { Label("Остановить команду", systemImage: "stop.circle") }
                    }
                    if sandboxWatcher.sortingInProgress {
                        Button { sandboxWatcher.cancelSorting() } label: { Label("Остановить сортировку", systemImage: "stop.circle") }
                    }
                }
                .padding(.top, 8)
            } label: {
                Label(context.isIsolatedTest ? "Инструменты тестового режима" : "Тестовые инструменты", systemImage: "hammer")
                    .font(.subheadline.weight(.medium))
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
    }

    private var diagnosticsSection: some View {
        DisclosureGroup(isExpanded: $isDiagnosticsExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                diagnosticRow("Наблюдатель песочницы", value: sandboxWatcher.isMonitoring ? "Работает" : "Остановлен")
                diagnosticRow("События наблюдателя", value: "\(sandboxWatcher.events)")
                diagnosticRow("Последний кандидат", value: SiloWellLocalization.message(sandboxWatcher.lastCompletedDownload, locale: locale))
                diagnosticRow("Готовность", value: SiloWellLocalization.message(sandboxWatcher.readinessStatus, locale: locale))
                diagnosticRow("Последний результат", value: SiloWellLocalization.message(sandboxWatcher.lastSortResult, locale: locale))
                if !context.isIsolatedTest {
                    diagnosticRow("Наблюдатель Downloads", value: liveDownloadsWatcher.isMonitoring ? "Работает" : "Остановлен")
                    diagnosticRow("Последний результат Downloads", value: SiloWellLocalization.message(liveDownloadsWatcher.lastSortResult, locale: locale))
                }
            }.padding(.top, 8)
        } label: {
            Label("Диагностика", systemImage: "stethoscope").font(.subheadline.weight(.medium))
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
    }

    private func historySection(title: String, entries: [SortHistoryItem], fileSizes: [String: Int64], realMode: Bool) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { disclosureState.sortHistoryExpanded },
            set: { disclosureState.sortHistoryExpanded = $0 }
        )) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text(SiloWellLocalization.text("history.sortLabel", locale: locale))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    sortHistoryPresetMenu
                    Spacer(minLength: 6)
                    Button {
                        refreshHistory(realMode: realMode)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.borderless)
                    .help(SiloWellLocalization.text("history.refresh", locale: locale))
                    .accessibilityLabel(SiloWellLocalization.text("history.refresh", locale: locale))
                    .accessibilityHint(SiloWellLocalization.text("history.refresh.hint", locale: locale))
                    .disabled(operationInProgress)
                    if SortHistoryToolbarState(isTestMode: !realMode, hasEntries: !entries.isEmpty,
                                               operationInProgress: operationInProgress).showsClearHistory {
                        Button(role: .destructive) {
                            if realMode { showingClearHistoryConfirmation = true }
                        } label: {
                            Image(systemName: "trash")
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.borderless)
                        .disabled(!SortHistoryToolbarState(isTestMode: !realMode, hasEntries: !entries.isEmpty,
                                                          operationInProgress: operationInProgress).canClearHistory)
                        .help(SiloWellLocalization.text(realMode ? "history.clear" : "history.clear.testMode", locale: locale))
                        .accessibilityLabel(SiloWellLocalization.text("history.clear", locale: locale))
                        .accessibilityHint(SiloWellLocalization.text(realMode ? "history.clear.hint" : "history.clear.testMode", locale: locale))
                    }
                }
                historyEntries(entries: sortedHistoryEntries(entries, fileSizes: fileSizes), fileSizes: fileSizes, realMode: realMode)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
            .padding(.top, 8)
        } label: {
            sectionHeading(title, subtitle: "Каждую операцию можно отменить отдельно, пока она доступна")
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: disclosureState.sortHistoryExpanded)
        .confirmationDialog(
            SiloWellLocalization.text("history.clear.confirmTitle", locale: locale),
            isPresented: $showingClearHistoryConfirmation,
            titleVisibility: .visible
        ) {
            Button(SiloWellLocalization.text("history.clear", locale: locale), role: .destructive) {
                clearSortHistory()
            }
            Button(SiloWellLocalization.text("Отмена", locale: locale), role: .cancel) { }
        } message: {
            Text(SiloWellLocalization.text("history.clear.confirmMessage", locale: locale))
        }
    }

    private var sortHistoryPresetMenu: some View {
        let selected = SortHistoryPreset.allCases.first { $0.order == historyOrder }
        let selectedTitleKey = selected?.titleKey ?? "history.newest"
        return Menu {
            ForEach(SortHistoryPreset.allCases) { preset in
                Button {
                    historyOrder = preset.order
                } label: {
                    if selected == preset {
                        Label(SiloWellLocalization.text(preset.titleKey, locale: locale), systemImage: "checkmark")
                    } else {
                        Text(SiloWellLocalization.text(preset.titleKey, locale: locale))
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(SiloWellLocalization.text(selectedTitleKey, locale: locale))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: 250, minHeight: 30, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(SiloWellLocalization.text("history.sortBy", locale: locale))
        .accessibilityValue(SiloWellLocalization.text(selectedTitleKey, locale: locale))
        .accessibilityHint(SiloWellLocalization.text("history.sortMenu.hint", locale: locale))
    }

    private func sectionHeading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(SiloWellLocalization.message(title, locale: locale)).font(.title3.weight(.semibold))
            Text(SiloWellLocalization.message(subtitle, locale: locale)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func emptyState(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
            Text(SiloWellLocalization.message(title, locale: locale)).font(.subheadline.weight(.medium))
            Text(SiloWellLocalization.message(detail, locale: locale)).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 23).padding(.horizontal, 18)
    }

    private func historyFileSize(_ entry: SortHistoryItem, fileSizes: [String: Int64]) -> String {
        guard let bytes = fileSizes[entry.id] else { return "—" }
        return SiloWellLocalization.bytes(bytes, locale: locale)
    }

    private func sortedHistoryEntries(_ entries: [SortHistoryItem], fileSizes: [String: Int64]) -> [SortHistoryItem] {
        return SortHistoryOrder.ordered(
            entries,
            by: historyOrder,
            locale: locale,
            fileSize: { fileSizes[$0.id] }
        )
    }

    private func setAutomaticSorting(_ enabled: Bool, for watcher: SandboxWatcher? = nil) {
        let target = watcher ?? activeWatcher
        target.automaticSortingEnabled = enabled
        if enabled { target.start() } else { target.stop() }
    }

    private func refreshCategoryStatistics() {
        categoryStatisticsRefreshID = UUID()
        let refreshID = categoryStatisticsRefreshID
        isRefreshingCategoryStatistics = true
        let root = context.downloadsDirectory
        let managedCategories = categories
        let isIsolatedTest = context.isIsolatedTest
        let rootIsValid = !isIsolatedTest || context.validate(root)
        DispatchQueue.global(qos: .utility).async {
            let result = rootIsValid
                ? DownloadsCategoryStatistics.collect(root: root, categories: managedCategories)
                : [:]
            DispatchQueue.main.async {
                guard categoryStatisticsRefreshID == refreshID else { return }
                categoryStatistics = result
                isRefreshingCategoryStatistics = false
            }
        }
    }

    private func openCategory(_ category: DownloadsCategory) {
        let root = context.downloadsDirectory
        guard (!context.isIsolatedTest || context.validate(root)),
              let directory = DownloadsCategoryStatistics.existingDirectory(root: root, category: category) else {
            return
        }
        NSWorkspace.shared.open(directory)
    }

    private func celebrateSuccessfulMove(in output: String) {
        guard let pulse = DownloadsPresentation.confirmedMove(from: output, categories: categories) else { return }
        categoryPulse = pulse
        categoryPulseArrived = false
        if reduceMotion {
            categoryPulseArrived = true
        } else {
            DispatchQueue.main.async { categoryPulseArrived = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            if categoryPulse?.id == pulse.id {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { categoryPulse = nil; categoryPulseArrived = false }
            }
        }
    }

    private func scanForDuplicates() {
        guard !isScanningForDuplicates else { return }
        guard context.validate(context.downloadsDirectory) else {
            duplicateScanSummary = "Сканирование отклонено: путь песочницы небезопасен."
            return
        }
        isScanningForDuplicates = true
        duplicateGroups = []
        duplicateScanSummary = nil
        let downloadsDirectory = context.downloadsDirectory

        Task {
            let result = await Task.detached(priority: .utility) {
                DuplicateFileScanner.scan(in: downloadsDirectory)
            }.value

            duplicateGroups = result.groups
            let duplicateCount = result.groups.reduce(0) { $0 + $1.files.count }
            if result.groups.isEmpty {
                duplicateScanSummary = String(format: SiloWellLocalization.text("duplicates.none", locale: locale), locale: locale, SiloWellLocalization.fileCount(result.examinedFileCount, locale: locale))
            } else {
                duplicateScanSummary = String(format: SiloWellLocalization.text("duplicates.found", locale: locale), locale: locale, result.groups.count, SiloWellLocalization.fileCount(duplicateCount, locale: locale), SiloWellLocalization.fileCount(result.examinedFileCount, locale: locale))
            }
            if result.unreadableFileCount > 0 {
                duplicateScanSummary? += " " + String(format: SiloWellLocalization.text("duplicates.unreadable", locale: locale), locale: locale, SiloWellLocalization.fileCount(result.unreadableFileCount, locale: locale))
            }
            isScanningForDuplicates = false
        }
    }

    @ViewBuilder
    private func historyEntries(
        entries: [SortHistoryItem],
        fileSizes: [String: Int64],
        realMode: Bool
    ) -> some View {
        if let message = historyErrors[realMode ? "real" : "sandbox"] {
            Text(SiloWellLocalization.message(message, locale: locale)).foregroundStyle(.secondary)
        } else if entries.isEmpty {
            Text("Операций пока нет").foregroundStyle(.secondary)
        } else {
            ForEach(entries) { entry in
                if let card = entry.independentCard {
                    IndependentHistoryCard(
                        item: card,
                        status: independentSandboxStatuses[entry.id],
                        activeAxis: activeIndependentAction?.operationID == entry.id ? activeIndependentAction?.axis : nil,
                        actionInProgress: operationInProgress,
                        onAction: { axis in performEngineIndependentAction(entry, axis: axis, realMode: realMode) },
                        onManualRename: { name in performEngineIndependentAction(entry, axis: "name", manualName: name, realMode: realMode) }
                    )
                } else {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 22, height: 24)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(entry.oldName) → \(entry.newName)")
                                .font(.system(.subheadline, weight: .medium))
                                .lineLimit(SortHistoryFilenameLayout.maximumLines)
                                .truncationMode(.middle)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .help("\(entry.oldName) → \(entry.newName)")
                                .accessibilityLabel(SiloWellLocalization.text("history.fileNames.accessibility", locale: locale) + ": \(entry.oldName) → \(entry.newName)")

                            let extensionName = URL(fileURLWithPath: entry.newName).pathExtension.uppercased()
                            Text(String(format: SiloWellLocalization.text("history.row.metadata", locale: locale),
                                        locale: locale,
                                        entry.formattedDate(locale: locale),
                                        historyFileSize(entry, fileSizes: fileSizes),
                                        extensionName.isEmpty ? "—" : extensionName))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if let reasonKey = entry.classificationReasonKey {
                                Text(SiloWellLocalization.text(reasonKey, locale: locale))
                                    .font(.caption2).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            HStack(spacing: 6) {
                                Text(SiloWellLocalization.categoryName(for: entry.category, locale: locale)).fontWeight(.medium)
                                Text("·")
                                Label(entry.stateDescription(locale: locale), systemImage: entry.stateSymbol)
                                    .foregroundStyle(entry.stateColor)
                                    .lineLimit(2)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if entry.independentVersion != 1 && entry.independentVersion != 3 {
                                Text("Новые действия недоступны: в старой записи нет подтверждённой идентичности файла. Доступна только прежняя отмена, если она безопасна.")
                                    .font(.caption2).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if entry.undoable {
                            Button {
                                undoHistoryEntry(entry, realMode: realMode)
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .help(SiloWellLocalization.text("history.undo", locale: locale))
                            .accessibilityLabel(SiloWellLocalization.text("history.undo", locale: locale))
                            .accessibilityHint(SiloWellLocalization.text("history.undo.hint", locale: locale))
                            .disabled(operationInProgress)
                        }
                    }
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.secondary.opacity(0.12)).frame(height: 1) }
                }
            }
        }
    }

    @ViewBuilder
    private var independentUndoRedoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("Независимые Undo/Redo", systemImage: "arrow.uturn.backward.circle")
                    .font(.headline)
                Spacer(minLength: 8)
                Button("Обновить") { refreshIndependentSandboxHistory() }
                    .buttonStyle(.borderless)
                    .disabled(operationInProgress)
            }
            Label("Тестовые файлы · это не настоящие загрузки",
                  systemImage: "checkmark.shield.fill")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let independentSandboxHistoryError {
                Label(SiloWellLocalization.message(independentSandboxHistoryError, locale: locale), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if independentSandboxHistory.isEmpty {
                Text("Операций пока нет").font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(independentSandboxHistory) { item in
                        independentHistoryCard(item)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.accentColor.opacity(0.22), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("История независимых действий в тестовом режиме")
    }

    private func independentHistoryCard(_ item: SandboxIndependentHistoryItem) -> some View {
        IndependentHistoryCard(
            item: item.independentCard,
            status: independentSandboxStatuses[item.id],
            activeAxis: activeIndependentAction?.operationID == item.id ? activeIndependentAction?.axis : nil,
            actionInProgress: operationInProgress,
            onAction: { axis in performIndependentSandboxAction(item, axis: axis) },
            onManualRename: { _ in }
        )
    }

    private func refreshIndependentSandboxHistory() {
        guard context.isIsolatedTest else {
            independentSandboxHistory = []
            independentSandboxHistoryError = nil
            return
        }
        let client = SandboxIndependentHistoryClient(context: context)
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try client.history() }
            DispatchQueue.main.async {
                switch result {
                case .success(let operations):
                    independentSandboxHistory = operations
                    independentSandboxHistoryError = nil
                case .failure(let error):
                    independentSandboxHistoryError = error.localizedDescription
                }
            }
        }
    }

    private func performIndependentSandboxAction(_ item: SandboxIndependentHistoryItem, axis: String) {
        guard context.isIsolatedTest, !operationInProgress else { return }
        operationInProgress = true
        let axisValue: IndependentHistoryAction.Axis = axis == "name" ? .name : .location
        activeIndependentAction = IndependentHistoryAction(operationID: item.id, axis: axisValue)
        independentSandboxStatuses[item.id] = axis == "name" ? "Переименование…" : "Перемещение…"
        let client = SandboxIndependentHistoryClient(context: context)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try client.toggle(operationID: item.id, axis: axis) }
            DispatchQueue.main.async {
                operationInProgress = false
                activeIndependentAction = nil
                switch result {
                case .success(let operations):
                    independentSandboxHistory = operations
                    independentSandboxHistoryError = nil
                    if axis == "name" {
                        independentSandboxStatuses[item.id] = item.nameIsRenamed
                            ? "Исходное имя восстановлено"
                            : "Новое имя применено"
                    } else {
                        independentSandboxStatuses[item.id] = item.isCategorized
                            ? "Файл возвращён в Загрузки"
                            : "Файл перемещён в \(item.category)"
                    }
                    refreshCategoryStatistics()
                case .failure(let error):
                    independentSandboxStatuses[item.id] = "Ошибка: \(error.localizedDescription)"
                    independentSandboxHistoryError = nil
                    refreshIndependentSandboxHistory()
                }
            }
        }
    }

    private func performEngineIndependentAction(_ item: SortHistoryItem, axis: String, manualName: String? = nil, realMode: Bool) {
        guard item.independentCard != nil,
              !(context.isIsolatedTest && realMode),
              !operationInProgress else { return }
        guard let operationContext = Self.engineContext(for: context, realMode: realMode) else {
            historyErrors[realMode ? "real" : "sandbox"] = "Действие отклонено: тестовая песочница имеет небезопасный путь."
            return
        }
        guard operationContext.validate(operationContext.downloadsDirectory),
              operationContext.validate(operationContext.dataDirectory),
              operationContext.validate(operationContext.temporaryDirectory) else {
            historyErrors[realMode ? "real" : "sandbox"] = "Действие отклонено: путь песочницы небезопасен."
            return
        }

        operationInProgress = true
        activeIndependentAction = IndependentHistoryAction(
            operationID: item.id, axis: axis == "name" ? .name : .location
        )
        independentSandboxStatuses[item.id] = axis == "name" ? "Переименование…" : "Перемещение…"
        let arguments = manualName.map { ["--independent-rename", item.id, $0] }
            ?? ["--independent-toggle", item.id, axis]
        let process = SortEngineClient(context: operationContext).makeProcess(arguments: arguments)
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            operationInProgress = false
            activeIndependentAction = nil
            independentSandboxStatuses[item.id] = "Ошибка запуска: \(error.localizedDescription)"
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            DispatchQueue.main.async {
                operationInProgress = false
                activeIndependentAction = nil
                if process.terminationStatus == 0 {
                    independentSandboxStatuses[item.id] = message.isEmpty ? "Операция выполнена" : message
                    refreshHistory(realMode: realMode)
                    refreshCategoryStatistics()
                } else {
                    independentSandboxStatuses[item.id] = "Ошибка: \(message.isEmpty ? "операция не выполнена" : message)"
                    refreshHistory(realMode: realMode)
                }
            }
        }
    }

    private func diagnosticRow(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(SiloWellLocalization.message(title, locale: locale))
                .font(.caption.weight(.medium))
            Text(SiloWellLocalization.message(value, locale: locale))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }

    private func runSandboxSort() {
        runSandboxOperation(
            title: "Результат сортировки",
            progress: "Сортировка тестовых файлов…",
            arguments: ["--apply"]
        )
    }


    private func undoSandboxSort() {
        runSandboxOperation(
            title: "Результат отмены",
            progress: "Отмена последней тестовой операции…",
            arguments: ["--undo"]
        )
    }

    private func showSortPreview() {
        runSandboxOperation(
            title: "Предпросмотр сортировки",
            progress: "Загрузка предпросмотра…",
            arguments: ["--preview"]
        )
    }

    private func refreshHistory(realMode: Bool) {
        if context.isIsolatedTest && realMode { return }
        guard let operationContext = Self.engineContext(for: context, realMode: realMode) else {
            historyErrors["sandbox"] = "Тестовая песочница имеет небезопасный путь."
            return
        }
        guard operationContext.validate(operationContext.downloadsDirectory),
              operationContext.validate(operationContext.dataDirectory),
              operationContext.validate(operationContext.temporaryDirectory) else {
            historyErrors[realMode ? "real" : "sandbox"] = "История отклонена: путь песочницы небезопасен."
            return
        }
        let process = SortEngineClient(context: operationContext).makeProcess(arguments: ["--history"])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let historyRoot = operationContext.downloadsDirectory
        let managedCategories = Set(categories.map(\.name))

        do {
            try process.run()
        } catch {
            historyErrors[realMode ? "real" : "sandbox"] = "Не удалось открыть историю: \(error.localizedDescription)"
            return
        }

        DispatchQueue.global(qos: .utility).async {
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let decoded = try? JSONDecoder().decode(SortHistoryResponse.self, from: bytes)
            var appBundleSizeCache: [String: Int64] = [:]
            let sizes = Dictionary(
                (decoded?.operations ?? []).compactMap { entry in
                    SortHistoryFileMetadata.sizeBytes(
                        for: entry,
                        root: historyRoot,
                        managedCategories: managedCategories,
                        appBundleSizeCache: &appBundleSizeCache
                    ).map { (entry.id, $0) }
                },
                uniquingKeysWith: { first, _ in first }
            )
            let message = String(data: bytes, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                let key = realMode ? "real" : "sandbox"
                if process.terminationStatus == 0, let decoded {
                    if realMode {
                        liveSortHistory = decoded.operations
                        liveSortHistorySizes = sizes
                    } else {
                        sandboxSortHistory = decoded.operations
                        sandboxSortHistorySizes = sizes
                    }
                    historyErrors.removeValue(forKey: key)
                } else {
                    historyErrors[key] = "Не удалось прочитать историю. \(message.trimmingCharacters(in: .whitespacesAndNewlines))"
                }
            }
        }
    }

    private func clearSortHistory() {
        guard !context.isIsolatedTest, !operationInProgress else { return }
        let operationContext = context
        operationInProgress = true
        let process = SortEngineClient(context: operationContext).makeProcess(arguments: ["--clear-history"])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output

        do {
            try process.run()
        } catch {
            operationInProgress = false
            historyErrors["real"] = "Не удалось очистить историю: \(error.localizedDescription)"
            return
        }

        DispatchQueue.global(qos: .utility).async {
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let message = String(data: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            DispatchQueue.main.async {
                operationInProgress = false
                if process.terminationStatus == 0 {
                    liveSortHistory = []
                    historyErrors.removeValue(forKey: "real")
                    refreshHistory(realMode: true)
                } else {
                    historyErrors["real"] = "Не удалось очистить историю. \(message)"
                }
            }
        }
    }

    private func undoHistoryEntry(_ entry: SortHistoryItem, realMode: Bool) {
        if context.isIsolatedTest && realMode { return }
        guard entry.undoable, !operationInProgress else { return }

        let watcher = realMode ? liveDownloadsWatcher : sandboxWatcher
        watcher.beginUndo()
        guard let operationContext = Self.engineContext(for: context, realMode: realMode) else {
            watcher.finishUndo()
            previewText = "Отмена отклонена: тестовая песочница имеет небезопасный путь."
            return
        }
        guard operationContext.validate(operationContext.downloadsDirectory),
              operationContext.validate(operationContext.dataDirectory),
              operationContext.validate(operationContext.temporaryDirectory) else {
            watcher.finishUndo()
            previewText = "Отмена отклонена: путь песочницы небезопасен."
            return
        }
        let process = SortEngineClient(context: operationContext).makeProcess(arguments: ["--undo", entry.id])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        resultTitle = "Отмена сортировки"
        previewText = "Отменяю операцию с «\(entry.oldName)»…"
        showingPreview = true

        do {
            try process.run()
            activeOperation = process
            operationInProgress = true
        } catch {
            watcher.finishUndo()
            previewText = "Ошибка запуска: \(error.localizedDescription)"
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: bytes, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                guard activeOperation === process else { return }
                activeOperation = nil
                operationInProgress = false
                watcher.finishUndo()
                if process.terminationReason == .uncaughtSignal {
                    previewText = "Операция остановлена.\n" + (text.isEmpty ? "" : text)
                } else if process.terminationStatus != 0 {
                    previewText = "Операция завершилась с ошибкой:\n" + (text.isEmpty ? "" : text)
                } else {
                    previewText = text.isEmpty ? "Нет результата." : text
                }
                refreshHistory(realMode: realMode)
            }
        }
    }

    private func runSandboxOperation(
        title: String,
        progress: String,
        arguments: [String]
    ) {
        guard !operationInProgress else { return }

        let isUndo = arguments.contains("--undo")
        if isUndo { sandboxWatcher.beginUndo() }

        resultTitle = title
        previewText = progress
        showingPreview = true

        let operationContext: DownloadsRuntimeContext
        if context.isIsolatedTest {
            operationContext = context
        } else if let isolated = try? DownloadsRuntimeContext.isolatedTest(
            projectRoot: context.projectRoot,
            sorterScript: context.sorterScript
        ) {
            operationContext = isolated
        } else {
            previewText = "Операция отклонена: тестовая песочница имеет небезопасный путь."
            return
        }
        guard operationContext.validate(operationContext.downloadsDirectory),
              operationContext.validate(operationContext.dataDirectory),
              operationContext.validate(operationContext.temporaryDirectory) else {
            if isUndo { sandboxWatcher.finishUndo() }
            previewText = "Операция отклонена: путь песочницы небезопасен."
            return
        }
        let process = SortEngineClient(context: operationContext).makeProcess(arguments: arguments)
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output

        do {
            try process.run()
            activeOperation = process
            operationInProgress = true
        } catch {
            if isUndo { sandboxWatcher.finishUndo() }
            previewText = "Ошибка запуска: \(error.localizedDescription)"
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: data, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                guard activeOperation === process else { return }
                activeOperation = nil
                operationInProgress = false
                if isUndo { sandboxWatcher.finishUndo() }
                refreshHistory(realMode: false)
                if process.terminationReason == .uncaughtSignal {
                    previewText = "Операция остановлена. Если перемещение успело завершиться, его можно отменить кнопкой «Отменить».\n" + text
                } else if process.terminationStatus != 0 {
                    previewText = "Операция завершилась с ошибкой:\n" + text
                } else {
                    previewText = text.isEmpty ? "Нет результата." : text
                }
            }
        }
    }

    private func cancelSandboxOperation() {
        guard let process = activeOperation, process.isRunning else { return }
        previewText = "Запрошена остановка. Проверяю результат операции…"
        process.terminate()
    }
}

private struct DownloadsCategoryCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @AccessibilityFocusState(for: .voiceOver) private var isVoiceOverFocused: Bool

    let category: DownloadsCategory
    let statistics: String
    let isCelebrating: Bool
    let pulseSymbol: String
    let pulseArrived: Bool
    let locale: Locale
    let onOpen: () -> Void

    private var isFocusedOrVoiceOverFocused: Bool { isFocused || isVoiceOverFocused }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    ZStack(alignment: .leading) {
                        Image(systemName: category.symbol)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(category.tint)
                            .frame(width: 27, height: 27)
                        if isCelebrating && !reduceMotion {
                            Image(systemName: pulseSymbol)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(category.tint)
                                .offset(x: pulseArrived ? 18 : -11)
                                .opacity(pulseArrived ? 0 : 0.95)
                            Capsule().fill(category.tint.opacity(pulseArrived ? 0 : 0.45))
                                .frame(width: 13, height: 2)
                                .offset(x: pulseArrived ? 8 : -17, y: 9)
                        }
                        if isCelebrating && reduceMotion {
                            Circle().stroke(category.tint.opacity(0.65), lineWidth: 1.5)
                                .frame(width: 25, height: 25)
                                .transition(.opacity)
                        }
                    }
                    Text(SiloWellLocalization.categoryName(for: category.name, locale: locale))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                Text(statistics)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                category.tint.opacity((colorScheme == .dark ? 0.12 : 0.07) + (isHovered ? 0.055 : 0)),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        category.tint.opacity(isFocusedOrVoiceOverFocused ? 0.72 : (isHovered ? 0.42 : 0.10)),
                        lineWidth: isFocusedOrVoiceOverFocused ? 2 : 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .scaleEffect(isHovered && !reduceMotion ? 1.01 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.7), value: pulseArrived)
        }
        .buttonStyle(DownloadsCategoryCardButtonStyle())
        .focused($isFocused)
        .accessibilityFocused($isVoiceOverFocused)
        .focusable()
        .onHover { hovering in
            os_signpost(.event, log: DownloadsUISignposts.log, name: "Category hover")
            isHovered = hovering
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .help(String(
            format: SiloWellLocalization.text("category.open", locale: locale),
            locale: locale,
            SiloWellLocalization.categoryName(for: category.name, locale: locale)
        ))
        .accessibilityLabel("\(SiloWellLocalization.categoryName(for: category.name, locale: locale)), \(statistics)")
        .accessibilityHint("Открывает существующую папку. Если папки нет, она не создаётся.")
    }
}

private struct DownloadsCategoryCardButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

enum DownloadsPrimarySection: CaseIterable, Hashable {
    case automation
    case categories
    case duplicates
    case history

    enum HistoryContent: Equatable {
        case sortHistory
        case independentUndoRedo
    }

    static func historyContent(isTestMode: Bool) -> HistoryContent {
        isTestMode ? .independentUndoRedo : .sortHistory
    }

    static func sortHistorySource(isTestMode: Bool) -> SortHistorySource {
        isTestMode ? .sandbox : .live
    }
}

enum SortHistorySource: Equatable { case live, sandbox }

struct DownloadsDisclosureState: Equatable {
    var duplicatesExpanded = false
    var sortHistoryExpanded = false

    mutating func toggleDuplicates() { duplicatesExpanded.toggle() }
    mutating func toggleSortHistory() { sortHistoryExpanded.toggle() }
}
