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
        // Legacy modal popup removed: unsorted files are now handled directly in the inline Downloads queue.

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
                    SortNotifications.postFileSorted(
                        fileName: filename,
                        summary: text,
                        isTestMode: !self.realDownloadsMode
                    )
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

    var extensionSummary: String {
        switch name {
        case "Документы": "pdf · docx · xlsx · txt"
        case "Изображения": "png · jpg · webp · svg · heic"
        case "Видео": "mp4 · mov · mkv · webm"
        case "Аудио": "mp3 · wav · flac · m4a"
        case "Архивы": "zip · rar · 7z · tar.gz"
        case "Программы": "dmg · pkg · app"
        case "Торренты": "torrent"
        case "Код": "swift · ts · json · py · sh"
        default: "Другие расширения"
        }
    }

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
    let onRequestManualRename: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @State private var isHovered = false
    @State private var isExpanded = false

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
            HStack(alignment: .center, spacing: 10) {
                fileIcon
                VStack(alignment: .leading, spacing: 2) {
                    fileName
                    locationLabel
                    if let reasonKey = item.classificationReasonKey {
                        Text(SiloWellLocalization.text(reasonKey, locale: locale))
                            .font(.system(size: 10.5))
                            .foregroundStyle(DownloadsEditorialPalette.muted.opacity(0.9))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    actionButtons
                    expandButton
                }
                .layoutPriority(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            if activeAxis == nil, let status, statusIsError {
                statusLine(status).padding(.horizontal, 12).padding(.bottom, 10)
            }
            if isExpanded {
                expandedDetails
                    .padding(11)
                    .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 11)
                    .transition(.opacity)
            }
        }
        // Lightweight translucent card over the shared window glass backdrop (no clipShape or per-row alert overhead).
        .background(
            Color.white.opacity(isHovered || isExpanded ? 0.14 : 0.085),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isHovered || isExpanded
                        ? Color.white.opacity(0.55)
                        : Color.white.opacity(0.16),
                    lineWidth: isHovered || isExpanded ? 1.1 : 0.75
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(format: SiloWellLocalization.text("file.location.accessibility", locale: locale), locale: locale, item.name, SiloWellLocalization.categoryName(for: item.currentLocationTitle, locale: locale)))
    }

    private var fileIcon: some View {
        let tint = Self.badgeTint(for: item.name)
        return ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.98), tint.opacity(0.76)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
            Image(systemName: Self.symbol(for: item.name))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white)
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }

    private var fileName: some View {
        Text(item.name)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DownloadsEditorialPalette.ink)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(item.name)
            .accessibilityLabel(
                locale.language.languageCode?.identifier == "ru"
                    ? "Текущее имя файла: \(item.name). Полный путь: \(item.currentPath)"
                    : "Current file name: \(item.name). Full path: \(item.currentPath)"
            )
    }

    private var locationLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: item.isCategorized ? "folder.fill" : "arrow.down.to.line")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(DownloadsEditorialPalette.muted.opacity(0.8))
            Text(SiloWellLocalization.categoryName(for: item.currentLocationTitle, locale: locale))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DownloadsEditorialPalette.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(locale.language.languageCode?.identifier == "ru" ? "Текущий путь: \(item.currentPath)" : "Current path: \(item.currentPath)")
        .accessibilityLabel(String(format: SiloWellLocalization.text("folder.path.accessibility", locale: locale), locale: locale, SiloWellLocalization.categoryName(for: item.currentLocationTitle, locale: locale), item.currentPath))
    }

    private var actionButtons: some View {
        HStack(spacing: 6) {
            actionButton(title: item.nameActionTitle,
                         accessibilityTitle: item.nameActionAccessibilityTitle, reason: item.nameUnavailableMessage,
                         available: item.nameActionVisible, axis: "name")
            actionButton(title: item.locationActionTitle,
                         accessibilityTitle: item.locationActionAccessibilityTitle, reason: item.locationUnavailableMessage,
                         available: item.locationActionVisible, axis: "location")
        }
    }

    private var expandButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                isExpanded.toggle()
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                .foregroundStyle(isHovered || isExpanded ? Color.white : DownloadsEditorialPalette.muted)
                .frame(width: 24, height: 24)
                .background(
                    Color.white.opacity(isHovered || isExpanded ? 0.16 : 0.08),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(isHovered || isExpanded ? 0.36 : 0.16), lineWidth: 0.7)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 6))
        .help(SiloWellLocalization.message(isExpanded ? "Скрыть подробности" : "Показать подробности файла", locale: locale))
        .accessibilityLabel(SiloWellLocalization.message(isExpanded ? "Скрыть подробности файла" : "Показать подробности файла", locale: locale))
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
        let isPath = label == "Полный путь"
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(SiloWellLocalization.message(label, locale: locale))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.62))
                .frame(width: 104, alignment: .leading)
            Text(value)
                .font(isPath ? .system(size: 10.5, design: .monospaced) : .system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.95))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func unavailableLine(_ reason: String, axis: String) -> some View {
        Label(SiloWellLocalization.message(reason.isEmpty ? (axis == "name" ? "Имя не менялось" : "Расположение не менялось") : reason, locale: locale),
              systemImage: reason.hasPrefix("Целевой путь занят") || reason.contains("изменились")
                ? "exclamationmark.circle" : "minus.circle")
            .font(.system(size: 11))
            .foregroundStyle(reason.hasPrefix("Целевой путь занят") || reason.contains("изменились") ? DownloadsEditorialPalette.coral : DownloadsEditorialPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func statusLine(_ value: String) -> some View {
        HStack(spacing: 6) {
            if activeAxis != nil {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            } else if statusIsError {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DownloadsEditorialPalette.coral).accessibilityHidden(true)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(DownloadsEditorialPalette.cobalt).accessibilityHidden(true)
            }
            Text(SiloWellLocalization.message(value, locale: locale))
                .foregroundStyle(statusIsError ? DownloadsEditorialPalette.coral : DownloadsEditorialPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11)).accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder
    private func actionButton(title: String, accessibilityTitle: String, reason: String, available: Bool, axis: String) -> some View {
        if available {
            let isLocation = axis == "location"
            Button {
                if axis == "name", item.needsManualName {
                    onRequestManualRename()
                } else {
                    onAction(axis)
                }
            } label: {
                HStack(spacing: 5) {
                    if activeAxis == (axis == "name" ? .name : .location) {
                        ProgressView().controlSize(.mini).accessibilityHidden(true)
                    } else {
                        Image(systemName: axis == "name" ? "pencil.line" : "folder.badge.minus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isLocation ? Color.white : DownloadsEditorialPalette.ink.opacity(0.88))
                            .accessibilityHidden(true)
                    }
                    Text(SiloWellLocalization.message(title, locale: locale).replacingOccurrences(of: "…", with: ""))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isLocation ? Color.white : DownloadsEditorialPalette.ink)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    isLocation
                        ? Color.accentColor.opacity(0.86)
                        : Color.white.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isLocation
                                ? Color.white.opacity(0.26)
                                : Color.white.opacity(0.22),
                            lineWidth: 0.8
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 7))
            .disabled(actionInProgress)
            .help(String(format: SiloWellLocalization.text("action.help.path", locale: locale), locale: locale, SiloWellLocalization.message(accessibilityTitle, locale: locale), item.currentPath))
            .accessibilityLabel(SiloWellLocalization.message(accessibilityTitle, locale: locale))
            .accessibilityHint(
                locale.language.languageCode?.identifier == "ru"
                    ? "Выполняет действие только для файла \(item.name)"
                    : "Performs the action only for file \(item.name)"
            )
        } else {
            HStack(spacing: 4) {
                if axis != "name" {
                    Image(systemName: "folder")
                        .font(.system(size: 10, weight: .medium))
                        .accessibilityHidden(true)
                }
                Text(axis == "name" ? item.nameActionInactiveTitle : item.locationActionInactiveTitle)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(DownloadsEditorialPalette.muted.opacity(0.62))
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(Color.black.opacity(0.025), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(DownloadsEditorialPalette.rule.opacity(0.32), lineWidth: 0.7)
            )
            .help("\(reason) · \(item.currentPath)")
            .accessibilityLabel(SiloWellLocalization.message(reason.isEmpty ? title : reason, locale: locale))
        }
    }

    private static func badgeTint(for name: String) -> Color {
        switch URL(fileURLWithPath: name).pathExtension.lowercased() {
        case "pdf", "doc", "docx", "txt", "md", "rtf":
            DownloadsEditorialPalette.cobalt
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "svg":
            Color(red: 0.14, green: 0.56, blue: 0.44)
        case "mp4", "mov", "m4v", "mkv":
            Color(red: 0.80, green: 0.36, blue: 0.18)
        case "zip", "7z", "rar", "tar", "gz":
            Color(red: 0.56, green: 0.38, blue: 0.22)
        case "app", "dmg", "pkg":
            Color(red: 0.36, green: 0.34, blue: 0.72)
        case "swift", "py", "js", "ts", "json", "html", "css":
            Color(red: 0.18, green: 0.44, blue: 0.68)
        default:
            DownloadsEditorialPalette.muted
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

private final class DownloadsDirectoryObserver {
    private let directory: URL
    private let onChange: () -> Void
    private var fileDescriptor: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var pendingWorkItem: DispatchWorkItem?

    init(directory: URL, onChange: @escaping () -> Void) {
        self.directory = directory
        self.onChange = onChange
    }

    func start() {
        stop()
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        fileDescriptor = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.pendingWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.onChange()
            }
            self.pendingWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
        }
        source.setCancelHandler { [fd] in
            close(fd)
        }
        self.source = source
        source.resume()
    }

    func stop() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        if let source {
            source.cancel()
            self.source = nil
            fileDescriptor = -1
        } else if fileDescriptor >= 0 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
    }

    deinit {
        stop()
    }
}

struct DownloadsView: View {
    @Environment(\.openWindow) private var openWindow
    let context: DownloadsRuntimeContext
    private let usesScreenshotLayout: Bool
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var categoryStatistics: [String: DownloadsCategoryFileStatistics] = [:]
    @State private var isRefreshingCategoryStatistics = false
    @State private var categoryStatisticsRefreshID = UUID()
    @State private var duplicateGroups: [DuplicateFileGroup] = []
    @State private var duplicateExaminedCount: Int = 0
    @State private var duplicateScanSummary: String?
    @State private var isShowingDuplicatesInfoPopover = false
    @State private var isScanningForDuplicates = false
    @State private var isRefreshingHistory = false
    @State private var hasLoadedHistory = false
    @State private var directoryObserver: DownloadsDirectoryObserver?
    @State private var duplicateActionError: String?
    @State private var duplicateToRename: URL?
    @State private var duplicateRenameInput = ""
    @State private var isShowingDuplicateRename = false
    @State private var duplicateToTrash: URL?
    @State private var isShowingDuplicateTrashConfirm = false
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
    @State private var editorialSearchText = ""
    @State private var editorialCategoryFilter: String? = nil
    @State private var showingClearHistoryConfirmation = false
    @State private var historyOrder: SortHistoryOrder = .newestFirst
    @State private var historyVisibleLimit: Int = 40
    @State private var historyRenameEntry: SortHistoryItem?
    @State private var historyRenameInput: String = ""
    @State private var isShowingHistoryRenameAlert: Bool = false
    @State private var screenshotShowsDuplicates = false
    @State private var screenshotSortButtonHovered = false
    @State private var screenshotAutomaticSortingHovered = false
    @StateObject private var existingDownloadsModel: ExistingDownloadsModel

    private var categories: [DownloadsCategory] {
        guard usesScreenshotLayout else { return DownloadsCategory.managed }
        let order = ["Программы", "Документы", "Изображения", "Код", "Архивы", "Видео", "Аудио", "Торренты", "Остальное"]
        return DownloadsCategory.managed.sorted { lhs, rhs in
            (order.firstIndex(of: lhs.name) ?? order.endIndex) < (order.firstIndex(of: rhs.name) ?? order.endIndex)
        }
    }
    private var sortHistorySource: SortHistorySource {
        DownloadsPrimarySection.sortHistorySource(isTestMode: context.isIsolatedTest)
    }

    @ObservedObject private var appState: DownloadsApplicationState
    @ObservedObject private var sandboxWatcher: SandboxWatcher
    @ObservedObject private var liveDownloadsWatcher: SandboxWatcher

    init(context: DownloadsRuntimeContext, appState: DownloadsApplicationState, usesScreenshotLayout: Bool = false) {
        self.context = context
        self.usesScreenshotLayout = usesScreenshotLayout
        _appState = ObservedObject(wrappedValue: appState)
        guard let sandboxWatcher = appState.sandboxWatcher,
              let liveDownloadsWatcher = appState.liveDownloadsWatcher else {
            preconditionFailure("A valid app state must provide Downloads watchers")
        }
        _sandboxWatcher = ObservedObject(wrappedValue: sandboxWatcher)
        _liveDownloadsWatcher = ObservedObject(wrappedValue: liveDownloadsWatcher)
        _existingDownloadsModel = StateObject(
            wrappedValue: ExistingDownloadsModel(client: SortEngineClient(context: context))
        )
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
        return Group {
            if usesScreenshotLayout {
                editorialDownloadsPage
            } else {
                ScrollView {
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
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .frame(maxWidth: 900, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(Color.clear)
        .navigationTitle(usesScreenshotLayout ? "" : "Downloads")
        .onReceive(NotificationCenter.default.publisher(for: .existingDownloadsFinished)) { _ in
            refreshCategoryStatistics()
            refreshHistory(realMode: !context.isIsolatedTest)
            if usesScreenshotLayout { Task { await existingDownloadsModel.refresh() } }
        }
        .toolbar {
            if !usesScreenshotLayout {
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
        }
        .onAppear {
            if usesScreenshotLayout {
                Task { await existingDownloadsModel.refresh() }
            }
            refreshCategoryStatistics()
            if context.isIsolatedTest {
                if sandboxWatcher.automaticSortingEnabled { sandboxWatcher.start() }
            } else {
                if liveDownloadsWatcher.automaticSortingEnabled { liveDownloadsWatcher.start() }
                refreshHistory(realMode: true)
            }
            refreshHistory(realMode: false)
            if context.isIsolatedTest { refreshIndependentSandboxHistory() }
            startLiveDirectoryObserver()
        }
        .onDisappear {
            directoryObserver?.stop()
            directoryObserver = nil
        }
        .onChange(of: liveDownloadsWatcher.sortingInProgress) { inProgress in
            if !inProgress {
                refreshHistory(realMode: true)
                refreshCategoryStatistics()
                if usesScreenshotLayout { Task { await existingDownloadsModel.refresh() } }
            }
        }
        .onChange(of: sandboxWatcher.sortingInProgress) { inProgress in
            if !inProgress {
                refreshHistory(realMode: false)
                refreshIndependentSandboxHistory()
                refreshCategoryStatistics()
                if usesScreenshotLayout { Task { await existingDownloadsModel.refresh() } }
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

    private var editorialDownloadsPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            editorialMasthead
                .padding(.bottom, 14)
            editorialFileList
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .zIndex(5)
        }
        .onChange(of: appState.selectedDownloadsSubtab) { newTab in
            handleDownloadsSubtabChange(newTab)
        }
        .onChange(of: existingDownloadsModel.files.count) { count in
            appState.downloadsFilesCount = count
        }
        .onChange(of: liveSortHistory.count) { count in
            if !context.isIsolatedTest { appState.downloadsHistoryCount = count }
        }
        .onChange(of: sandboxSortHistory.count) { count in
            if context.isIsolatedTest { appState.downloadsHistoryCount = count }
        }
        .onChange(of: duplicateGroups.count) { _ in
            appState.downloadsDuplicatesCount = duplicateGroups.reduce(0) { $0 + $1.files.count }
        }
        .onAppear {
            syncSidebarDownloadsCounts()
        }
        .padding(.horizontal, 24)
        .padding(.top, 0)
        .padding(.bottom, 14)
        .foregroundStyle(DownloadsEditorialPalette.ink)
        .background(Color.clear)
        .accessibilityIdentifier("downloads.editorial.page")
    }

    private func handleDownloadsSubtabChange(_ newTab: DownloadsSidebarSubtab) {
        if newTab == .files {
            Task { await existingDownloadsModel.refresh() }
        } else if newTab == .history {
            refreshHistory(realMode: !context.isIsolatedTest)
        }
    }

    private func syncSidebarDownloadsCounts() {
        appState.downloadsFilesCount = existingDownloadsModel.files.count
        let historySource = DownloadsPrimarySection.sortHistorySource(isTestMode: context.isIsolatedTest)
        appState.downloadsHistoryCount = (historySource == .sandbox ? sandboxSortHistory : liveSortHistory).count
        appState.downloadsDuplicatesCount = duplicateGroups.reduce(0) { $0 + $1.files.count }
    }

    private var editorialMasthead: some View {
        VStack(alignment: .leading, spacing: 6) {
            EditorialBrandWordmark(
                fontSize: 44,
                text: SiloWellLocalization.text("downloads.editorial.titleLine1", locale: locale)
            )
            EditorialSectionSubtitle(
                text: SiloWellLocalization.text("downloads.editorial.titleLine2", locale: locale),
                symbol: "arrow.down.circle.fill",
                color: DownloadsEditorialPalette.coral,
                useAnimatedFolder: true
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 0)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("downloads.editorial.masthead")
    }

    private var editorialOrganizeButton: some View {
        let isDisabled = !existingDownloadsModel.canSort
            || existingDownloadsModel.isSorting
            || activeWatcher.automaticSortingSafetyIssueKey != nil
        return Button {
            guard existingDownloadsModel.canSort else { return }
            Task { await existingDownloadsModel.sortSelected() }
        } label: {
            HStack(spacing: 8) {
                if existingDownloadsModel.isSorting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text(locale.language.languageCode?.identifier == "ru" ? "Перемещение…" : "Moving…")
                        .font(.system(size: 13, weight: .semibold))
                } else {
                    Text(SiloWellLocalization.text("downloads.editorial.organize", locale: locale))
                        .font(.system(size: 13, weight: .semibold))
                    if !existingDownloadsModel.selected.isEmpty {
                        Text("· \(existingDownloadsModel.selected.count)")
                            .font(.system(size: 12.5, weight: .bold))
                            .monospacedDigit()
                    }
                    Image(systemName: "arrow.right")
                        .font(.system(size: 12.5, weight: .semibold))
                }
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isDisabled ? Color.accentColor.opacity(0.45) : Color.accentColor.opacity(0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 10))
        .disabled(isDisabled)
        .accessibilityHint(SiloWellLocalization.text(context.isIsolatedTest ? "downloads.preview.sandboxSortHint" : "downloads.preview.sortHint", locale: locale))
        .accessibilityIdentifier("downloads.editorial.organize")
    }

    private var filteredEditorialFiles: [ExistingDownload] {
        let query = editorialSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return existingDownloadsModel.files.filter { file in
            if let filter = editorialCategoryFilter, file.category != filter { return false }
            if !query.isEmpty {
                return file.name.lowercased().contains(query)
                    || SiloWellLocalization.categoryName(for: file.category, locale: locale).lowercased().contains(query)
            }
            return true
        }
    }

    private func editorialFileCountText(_ count: Int) -> String {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        if isRussian {
            let mod100 = count % 100
            let mod10 = count % 10
            let noun: String
            if mod100 >= 11 && mod100 <= 14 { noun = "файлов" }
            else if mod10 == 1 { noun = "файл" }
            else if mod10 >= 2 && mod10 <= 4 { noun = "файла" }
            else { noun = "файлов" }
            return "\(count) \(noun)"
        }
        return count == 1 ? "1 file" : "\(count) files"
    }

    private var editorialFileList: some View {
        let allFiles = existingDownloadsModel.files
        let totalSize = allFiles.reduce(Int64(0)) { $0 + $1.size }
        let displayedFiles = filteredEditorialFiles
        let countsByCategory = Dictionary(grouping: allFiles, by: { $0.category }).mapValues { $0.count }
        let selectedCategory = existingDownloadsModel.files
            .first(where: { existingDownloadsModel.selected.contains($0.id) })?.category
        let historySource = DownloadsPrimarySection.sortHistorySource(isTestMode: context.isIsolatedTest)
        let historyEntries = historySource == .sandbox ? sandboxSortHistory : liveSortHistory
        let historySizes = historySource == .sandbox ? sandboxSortHistorySizes : liveSortHistorySizes

        return VStack(alignment: .leading, spacing: 12) {
            if appState.selectedDownloadsSubtab == .history {
                editorialHistoryContent(entries: historyEntries, fileSizes: historySizes, realMode: !context.isIsolatedTest)
            } else if appState.selectedDownloadsSubtab == .duplicates {
                editorialDuplicatesContent
            } else {
                // Compact search bar across from Organize button
                HStack(spacing: 12) {
                    EditorialSearchField(
                        placeholder: locale.language.languageCode?.identifier == "ru" ? "Поиск файлов…" : "Search files…",
                        text: $editorialSearchText,
                        height: 36,
                        clearAccessibilityLabel: locale.language.languageCode?.identifier == "ru" ? "Очистить поиск" : "Clear search",
                        accessibilityIdentifier: "downloads.editorial.search"
                    )
                    .frame(maxWidth: .infinity)

                    editorialOrganizeButton
                }

                // All 9 category cards — always visible with unique color & icon
                editorialCategoryCardsGrid(countsByCategory: countsByCategory, selectedCategory: selectedCategory)

                // Variant A — Glass Inbox Container (empty & active states unified)
                editorialInboxContainer(
                    allFiles: allFiles,
                    displayedFiles: displayedFiles,
                    totalSize: totalSize
                )

                if let error = existingDownloadsModel.error {
                    let isRussian = locale.language.languageCode?.identifier == "ru"
                    let displayError: String = {
                        if error.localizedCaseInsensitiveContains("xcode-select") || error.localizedCaseInsensitiveContains("No developer tools") {
                            return isRussian
                                ? "Для сортировки «Загрузок» требуется Python 3 (Command Line Tools). Установите их в системном окне или командой: xcode-select --install"
                                : "Sorting Downloads requires Python 3 (Command Line Tools). Install them from the system prompt or run: xcode-select --install"
                        }
                        return SiloWellLocalization.message(error, locale: locale)
                    }()
                    Label(displayError, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11))
                        .foregroundStyle(DownloadsEditorialPalette.coral)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(error)
                }
            } // end files tab
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func editorialInboxContainer(
        allFiles: [ExistingDownload],
        displayedFiles: [ExistingDownload],
        totalSize: Int64
    ) -> some View {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(spacing: 0) {
            if existingDownloadsModel.isBusy && allFiles.isEmpty {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(isRussian ? "Проверяю папку Загрузки…" : "Checking Downloads…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 32)
            } else if displayedFiles.isEmpty {
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color(red: 0.18, green: 0.78, blue: 0.48).opacity(0.18))
                            .frame(width: 48, height: 48)
                        Circle()
                            .strokeBorder(Color(red: 0.24, green: 0.84, blue: 0.54).opacity(0.45), lineWidth: 1)
                            .frame(width: 48, height: 48)
                        Image(systemName: "checkmark")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Color(red: 0.30, green: 0.88, blue: 0.58))
                    }

                    VStack(spacing: 4) {
                        Text(isRussian ? "Всё разобрано" : "All organized")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(DownloadsEditorialPalette.ink)
                        Text(isRussian ? "Новые файлы появятся здесь автоматически" : "New files will appear here automatically")
                            .font(.system(size: 12.5))
                            .foregroundStyle(DownloadsEditorialPalette.muted)
                    }

                    Button {
                        let configuration = NSWorkspace.OpenConfiguration()
                        configuration.activates = true
                        NSWorkspace.shared.open(context.downloadsDirectory, configuration: configuration, completionHandler: nil)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(isRussian ? "Открыть Загрузки" : "Open Downloads")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(Color.primary.opacity(0.92))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 15))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 28)
                .padding(.horizontal, 20)
            } else {
                // Active queue header bar integrated inside the glass container
                let displayedIDs = Set(displayedFiles.map(\.id))
                let allDisplayedSelected = !displayedIDs.isEmpty && displayedIDs.isSubset(of: existingDownloadsModel.selected)
                HStack(spacing: 8) {
                    Text(isRussian ? "Очередь сортировки" : "Sort queue")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)

                    Button {
                        if allDisplayedSelected {
                            existingDownloadsModel.selected.subtract(displayedIDs)
                        } else {
                            existingDownloadsModel.selected.formUnion(displayedIDs)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: allDisplayedSelected ? "checkmark.square.fill" : "square")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(allDisplayedSelected
                                 ? (isRussian ? "Снять выбор" : "Deselect all")
                                 : (isRussian ? "Выбрать все" : "Select all"))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(allDisplayedSelected ? Color.white : DownloadsEditorialPalette.ink.opacity(0.90))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule()
                                .fill(allDisplayedSelected ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.10))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(allDisplayedSelected ? 0.24 : 0.18), lineWidth: 0.7)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 12))
                    .accessibilityIdentifier("downloads.editorial.selectAll")

                    if let activeFilter = editorialCategoryFilter {
                        let activeTint = Self.editorialCategoryTint(for: activeFilter)
                        Button {
                            editorialCategoryFilter = nil
                        } label: {
                            HStack(spacing: 4) {
                                Text(SiloWellLocalization.categoryName(for: activeFilter, locale: locale))
                                    .font(.system(size: 11, weight: .semibold))
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                            }
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(activeTint.opacity(0.85), in: Capsule())
                        }
                        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 10))
                    }

                    if existingDownloadsModel.isRefreshing {
                        ProgressView().controlSize(.mini)
                    }

                    Spacer(minLength: 8)

                    Text("\(editorialFileCountText(allFiles.count)) · \(SiloWellLocalization.bytes(totalSize, locale: locale))")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.82))
                        .monospacedDigit()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.7))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(height: 0.75)

                SiloWellThinScrollView(dynamicTrailingGutter: 10) {
                    LazyVStack(spacing: 0) {
                        ForEach(displayedFiles) { file in
                            editorialFileRow(file)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .silowellScrollEdgeEffect()
                .accessibilityIdentifier("downloads.editorial.fileRows")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.white.opacity(0.075), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.85))
        .clipShape(shape)
        .animation(reduceMotion ? nil : .interpolatingSpring(mass: 0.75, stiffness: 170, damping: 16), value: displayedFiles.isEmpty)
    }

    private var editorialAutoSortSwitch: some View {
        let isOn = activeWatcher.automaticSortingEnabled
        let isDisabled = activeWatcher.automaticSortingSafetyIssueKey != nil
        return Button {
            guard !isDisabled else { return }
            setAutomaticSorting(!isOn)
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(isOn ? Color(red: 0.16, green: 0.68, blue: 0.34) : DownloadsEditorialPalette.muted.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text(SiloWellLocalization.text("downloads.preview.automaticSorting", locale: locale))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)
                    .lineLimit(1)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? DownloadsEditorialPalette.cobalt : DownloadsEditorialPalette.rule.opacity(0.55))
                        .frame(width: 36, height: 20)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 16, height: 16)
                        .shadow(color: Color.black.opacity(0.18), radius: 1.5, x: 0, y: 1)
                        .padding(2)
                }
                .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isOn)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .silowellGlassCapsule(interactive: false, tint: isOn ? Color.accentColor.opacity(0.14) : nil)
            .contentShape(Capsule())
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 16))
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1.0)
        .accessibilityLabel(SiloWellLocalization.text("downloads.preview.automaticSorting", locale: locale))
        .accessibilityValue(isOn ? "ON" : "OFF")
        .accessibilityIdentifier("downloads.editorial.automaticSorting")
    }

    private func editorialTabPill(title: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .fontWeight(isSelected ? .bold : .medium)
                if count > 0 {
                    Text("· \(count)")
                        .monospacedDigit()
                        .opacity(isSelected ? 0.88 : 0.68)
                }
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .foregroundStyle(isSelected ? Color.white : DownloadsEditorialPalette.ink)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(DownloadsEditorialPalette.cobalt)
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.clear)
                        .silowellGlassCard(cornerRadius: 8, interactive: false)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.clear : DownloadsEditorialPalette.rule.opacity(0.7), lineWidth: 0.9)
            )
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
    }

    private func editorialHistoryContent(entries: [SortHistoryItem], fileSizes: [String: Int64], realMode: Bool) -> some View {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        let sorted = sortedHistoryEntries(entries, fileSizes: fileSizes)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(isRussian ? "История сортировки" : "Sort history")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)
                if !sorted.isEmpty {
                    Text("\(sorted.count)")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.90))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
                }
                Spacer()
                editorialHistorySortMenu
                EditorialRefreshButton(
                    size: 32,
                    isRefreshing: isRefreshingHistory,
                    isDisabled: operationInProgress,
                    helpText: locale.language.languageCode?.identifier == "ru" ? "Обновить историю" : "Refresh history"
                ) {
                    refreshHistory(realMode: realMode)
                }
            }
            .zIndex(5)

            if sorted.isEmpty && (!hasLoadedHistory || isRefreshingHistory) {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(isRussian ? "Загрузка истории…" : "Loading history…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .silowellGlassCard(cornerRadius: 11, interactive: false)
            } else if sorted.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(isRussian ? "История пока пуста" : "No history yet")
                        .font(.system(size: 14, weight: .semibold))
                    Text(isRussian ? "Здесь появятся отсортированные и переименованные файлы с возможностью отката." : "Sorted and renamed files will appear here with undo controls.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .silowellGlassCard(cornerRadius: 11, interactive: false)
            } else {
                let visibleEntries = Array(sorted.prefix(historyVisibleLimit))
                let remainingCount = max(0, sorted.count - visibleEntries.count)
                SiloWellThinScrollView(dynamicTrailingGutter: 18) {
                    LazyVStack(spacing: 8) {
                        historyEntries(entries: visibleEntries, fileSizes: fileSizes, realMode: realMode)
                        if remainingCount > 0 {
                            Button {
                                historyVisibleLimit += 40
                            } label: {
                                Text(isRussian ? "Показать ещё (\(remainingCount))" : "Show more (\(remainingCount))")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DownloadsEditorialPalette.ink)
                                    .padding(.horizontal, 16)
                                    .frame(height: 32)
                                    .background(Color.white.opacity(0.10), in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8))
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 16))
                            .padding(.top, 4)
                        }
                    }
                    .padding(.bottom, 28)
                    .padding(.leading, 2)
                }
                .silowellScrollEdgeEffect()
            }
        }
        .alert("Переименовать файл", isPresented: $isShowingHistoryRenameAlert) {
            TextField("Новое имя файла", text: $historyRenameInput)
            Button("Отмена", role: .cancel) { historyRenameEntry = nil }
            Button("Переименовать") {
                if let entry = historyRenameEntry {
                    performEngineIndependentAction(entry, axis: "name", manualName: historyRenameInput, realMode: realMode)
                }
                historyRenameEntry = nil
            }
        } message: {
            Text("Введите имя без пути. Расширение файла будет сохранено.")
        }
    }

    private func duplicatesInfoPopoverContent(isRussian: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(isRussian ? "Как работает поиск дубликатов" : "How duplicate scan works")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(DownloadsEditorialPalette.ink)

            VStack(alignment: .leading, spacing: 9) {
                duplicatesInfoRow(
                    symbol: "doc.text.magnifyingglass",
                    tint: Color.accentColor,
                    title: isRussian ? "Сравнивается содержимое" : "Compares file contents",
                    detail: isRussian
                        ? "Проверка идёт по размеру и SHA-256 хешу — имя файла не учитывается."
                        : "Files are matched by size and SHA-256 hash — file names are ignored."
                )
                duplicatesInfoRow(
                    symbol: "hand.tap",
                    tint: Color(red: 0.24, green: 0.80, blue: 0.56),
                    title: isRussian ? "Только по вашему выбору" : "Only by your choice",
                    detail: isRussian
                        ? "Ни один файл не перемещается и не удаляется автоматически."
                        : "No file is moved or deleted automatically."
                )
                duplicatesInfoRow(
                    symbol: "trash",
                    tint: DownloadsEditorialPalette.coral,
                    title: isRussian ? "Переименование не скрывает дубликат" : "Renaming keeps duplicates",
                    detail: isRussian
                        ? "Чтобы убрать файл из списка дубликатов, удалите лишнюю копию в Корзину."
                        : "To remove a file from duplicates, move the extra copy to Trash."
                )
            }
        }
        .padding(14)
        .frame(width: 310, alignment: .leading)
    }

    private func duplicatesInfoRow(symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var editorialDuplicatesContent: some View {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text(isRussian ? "Поиск дубликатов" : "Duplicate scan")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                    if !duplicateGroups.isEmpty {
                        Text("\(duplicateGroups.count)")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.90))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 2.5)
                            .background(Color.white.opacity(0.12), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
                    }
                    Button {
                        isShowingDuplicatesInfoPopover.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(isShowingDuplicatesInfoPopover ? Color.white : DownloadsEditorialPalette.muted)
                            .frame(width: 24, height: 24)
                            .contentShape(Circle())
                    }
                    .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.08, pressScale: 0.92, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 12))
                    .accessibilityLabel(isRussian ? "Как работает поиск дубликатов" : "How duplicate scan works")
                    .popover(isPresented: $isShowingDuplicatesInfoPopover, arrowEdge: .bottom) {
                        duplicatesInfoPopoverContent(isRussian: isRussian)
                    }
                }
                Spacer()
                Button { scanForDuplicates() } label: {
                    HStack(spacing: 6) {
                        if isScanningForDuplicates {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "doc.on.doc.magnifyingglass")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        Text(isRussian ? "Проверить" : "Scan")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 13)
                    .frame(height: 32)
                    .background(DownloadsEditorialPalette.cobalt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
                .disabled(isScanningForDuplicates)
            }

            if isScanningForDuplicates {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(isRussian ? "Сравниваю содержимое файлов…" : "Comparing file contents…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                }
            } else if duplicateGroups.isEmpty, let duplicateScanSummary {
                Text(SiloWellLocalization.message(duplicateScanSummary, locale: locale))
                    .font(.system(size: 11.5))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
            }

            if let duplicateActionError {
                Label(duplicateActionError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DownloadsEditorialPalette.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if duplicateGroups.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(isRussian ? "Дубликаты не найдены" : "No duplicates found")
                        .font(.system(size: 14, weight: .semibold))
                    Text(isRussian ? "Нажмите «Проверить», чтобы безопасно сравнить содержимое файлов." : "Click Scan to safely compare file contents.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .silowellGlassCard(cornerRadius: 11, interactive: false)
            } else {
                SiloWellThinScrollView(dynamicTrailingGutter: 18) {
                    LazyVStack(spacing: 9) {
                        ForEach(Array(duplicateGroups.enumerated()), id: \.element.id) { index, group in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(String(format: SiloWellLocalization.text("duplicates.group", locale: locale), locale: locale, index + 1, SiloWellLocalization.bytes(group.size, locale: locale)))
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(DownloadsEditorialPalette.ink)
                                ForEach(group.files, id: \.self) { file in
                                    HStack(alignment: .center, spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(file.lastPathComponent)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(DownloadsEditorialPalette.ink)
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                                .help(file.lastPathComponent)
                                            Text(file.deletingLastPathComponent().path)
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(DownloadsEditorialPalette.muted)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                                .help(file.deletingLastPathComponent().path)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        HStack(spacing: 6) {
                                            duplicateActionChip(
                                                title: isRussian ? "В Finder" : "Reveal",
                                                symbol: "folder",
                                                tint: DownloadsEditorialPalette.ink
                                            ) {
                                                NSWorkspace.shared.activateFileViewerSelecting([file])
                                            }
                                            duplicateActionChip(
                                                title: isRussian ? "Переименовать" : "Rename",
                                                symbol: "pencil.line",
                                                tint: DownloadsEditorialPalette.ink
                                            ) {
                                                duplicateToRename = file
                                                duplicateRenameInput = file.deletingPathExtension().lastPathComponent
                                                isShowingDuplicateRename = true
                                            }
                                            duplicateActionChip(
                                                title: isRussian ? "В Корзину" : "Move to Trash",
                                                symbol: "trash",
                                                tint: DownloadsEditorialPalette.coral
                                            ) {
                                                duplicateToTrash = file
                                                isShowingDuplicateTrashConfirm = true
                                            }
                                        }
                                        .layoutPriority(1)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 9)
                                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7))
                                }
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                            )
                        }
                    }
                    .padding(.bottom, 14)
                }
            }
        }
        .alert(isRussian ? "Переименовать файл" : "Rename file", isPresented: $isShowingDuplicateRename) {
            TextField(isRussian ? "Новое имя без расширения" : "New name without extension", text: $duplicateRenameInput)
            Button(isRussian ? "Отмена" : "Cancel", role: .cancel) { duplicateToRename = nil }
            Button(isRussian ? "Переименовать" : "Rename") {
                if let target = duplicateToRename {
                    renameDuplicateFile(target, newBaseName: duplicateRenameInput)
                }
                duplicateToRename = nil
            }
        } message: {
            Text(isRussian ? "Расширение файла будет сохранено автоматически." : "The file extension will be preserved automatically.")
        }
        .alert(isRussian ? "Переместить копию в Корзину?" : "Move duplicate to Trash?", isPresented: $isShowingDuplicateTrashConfirm) {
            Button(isRussian ? "Отмена" : "Cancel", role: .cancel) { duplicateToTrash = nil }
            Button(isRussian ? "В Корзину" : "Move to Trash", role: .destructive) {
                if let target = duplicateToTrash {
                    trashDuplicateFile(target)
                }
                duplicateToTrash = nil
            }
        } message: {
            Text(duplicateToTrash?.lastPathComponent ?? "")
        }
    }

    private func duplicateActionChip(title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        let isCoral = tint == DownloadsEditorialPalette.coral
        return Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .frame(height: 25)
            .background {
                if isCoral {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(DownloadsEditorialPalette.coral.opacity(0.14))
                } else {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(Color.clear)
                        .silowellGlassCard(cornerRadius: 6.5, interactive: false)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .strokeBorder(
                        isCoral ? DownloadsEditorialPalette.coral.opacity(0.32) : DownloadsEditorialPalette.rule.opacity(0.62),
                        lineWidth: 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 6.5))
    }

    private func renameDuplicateFile(_ file: URL, newBaseName: String) {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        let trimmed = newBaseName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(":"), trimmed != ".", trimmed != ".." else {
            duplicateActionError = isRussian ? "Укажите корректное имя без слэшей." : "Enter a valid filename without slashes."
            return
        }
        let ext = file.pathExtension
        let newName = ext.isEmpty ? trimmed : "\(trimmed).\(ext)"
        let destination = file.deletingLastPathComponent().appendingPathComponent(newName)
        guard destination != file else { return }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            duplicateActionError = isRussian ? "Файл с именем «\(newName)» уже существует." : "A file named \"\(newName)\" already exists."
            return
        }
        do {
            try FileManager.default.moveItem(at: file, to: destination)
            duplicateActionError = nil
            duplicateGroups = duplicateGroups.map { group in
                DuplicateFileGroup(
                    digest: group.digest,
                    files: group.files.map { $0 == file ? destination : $0 },
                    size: group.size
                )
            }
            if usesScreenshotLayout { Task { await existingDownloadsModel.refresh() } }
            refreshCategoryStatistics()
        } catch {
            duplicateActionError = (isRussian ? "Не удалось переименовать: " : "Could not rename: ") + error.localizedDescription
        }
    }

    private func trashDuplicateFile(_ file: URL) {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        do {
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
            duplicateActionError = nil
            duplicateGroups = duplicateGroups.compactMap { group in
                let remaining = group.files.filter { $0 != file }
                guard remaining.count >= 2 else { return nil }
                return DuplicateFileGroup(digest: group.digest, files: remaining, size: group.size)
            }
            if usesScreenshotLayout { Task { await existingDownloadsModel.refresh() } }
            refreshCategoryStatistics()
        } catch {
            duplicateActionError = (isRussian ? "Не удалось переместить в Корзину: " : "Could not move to Trash: ") + error.localizedDescription
        }
    }

    private static func editorialCategoryTint(for name: String) -> Color {
        switch name {
        case "Программы": Color(red: 0.38, green: 0.42, blue: 0.96)   // Indigo
        case "Документы": Color(red: 0.22, green: 0.56, blue: 0.98)   // Sky Blue
        case "Изображения": Color(red: 0.18, green: 0.74, blue: 0.52) // Emerald
        case "Код": Color(red: 0.16, green: 0.68, blue: 0.78)         // Teal
        case "Архивы": Color(red: 0.88, green: 0.60, blue: 0.20)      // Amber
        case "Видео": Color(red: 0.94, green: 0.36, blue: 0.28)       // Coral
        case "Аудио": Color(red: 0.92, green: 0.34, blue: 0.62)       // Rose
        case "Торренты": Color(red: 0.64, green: 0.40, blue: 0.96)    // Violet
        default: Color(red: 0.54, green: 0.58, blue: 0.64)            // Slate
        }
    }

    private func editorialCategoryCardsGrid(countsByCategory: [String: Int], selectedCategory: String?) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(categories) { category in
                let queuedCount = countsByCategory[category.name] ?? 0
                let folderCount = categoryStatistics[category.name]?.fileCount ?? 0
                let hasAny = folderCount > 0 || queuedCount > 0
                let tint = Self.editorialCategoryTint(for: category.name)
                let isSelected = editorialCategoryFilter == category.name || (editorialCategoryFilter == nil && selectedCategory == category.name)
                Button {
                    openCategory(category)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [tint.opacity(hasAny || isSelected ? 0.98 : 0.72), tint.opacity(hasAny || isSelected ? 0.78 : 0.48)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            Image(systemName: category.symbol)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.white)
                        }
                        .frame(width: 36, height: 36)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(SiloWellLocalization.categoryName(for: category.name, locale: locale))
                                .font(.system(size: 13, weight: isSelected || hasAny ? .semibold : .medium))
                                .foregroundStyle(isSelected || hasAny ? Color.primary.opacity(0.95) : Color.primary.opacity(0.78))
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text("\(folderCount)")
                                    .font(.system(size: 12, weight: folderCount > 0 ? .bold : .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(folderCount > 0 ? Color.primary.opacity(0.92) : Color.primary.opacity(0.62))
                                if queuedCount > 0 {
                                    Text("+\(queuedCount)")
                                        .font(.system(size: 10, weight: .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(Color.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(tint, in: Capsule())
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                isSelected
                                    ? tint.opacity(0.28)
                                    : (hasAny ? tint.opacity(0.16) : Color.black.opacity(0.16))
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? tint.opacity(0.85)
                                    : (hasAny ? tint.opacity(0.48) : Color.white.opacity(0.22)),
                                lineWidth: isSelected ? 1.3 : 0.9
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 12))
                .help(
                    queuedCount > 0
                        ? (locale.language.languageCode?.identifier == "ru"
                            ? "Открыть папку «\(SiloWellLocalization.categoryName(for: category.name, locale: locale))» (в очереди на сортировку: +\(queuedCount))"
                            : "Open “\(SiloWellLocalization.categoryName(for: category.name, locale: locale))” (+\(queuedCount) waiting to sort)")
                        : (locale.language.languageCode?.identifier == "ru"
                            ? "Открыть папку «\(SiloWellLocalization.categoryName(for: category.name, locale: locale))»"
                            : "Open “\(SiloWellLocalization.categoryName(for: category.name, locale: locale))”")
                )
                .accessibilityIdentifier("downloads.editorial.destination.\(category.id)")
            }
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 3)
        .accessibilityIdentifier("downloads.editorial.destinations")
    }

    private func editorialFilterChip(title: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .fontWeight(isSelected ? .semibold : .medium)
                Text("· \(count)")
                    .monospacedDigit()
                    .opacity(isSelected ? 0.88 : 0.72)
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .foregroundStyle(isSelected ? Color.white : DownloadsEditorialPalette.ink)
            .background(
                isSelected ? DownloadsEditorialPalette.cobalt : DownloadsEditorialPalette.cardPaper.opacity(0.82),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Color.clear : DownloadsEditorialPalette.rule.opacity(0.75), lineWidth: 0.8)
            )
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 14))
    }

    private func editorialFileRow(_ file: ExistingDownload) -> some View {
        let selected = existingDownloadsModel.selected.contains(file.id)
        let finished = existingDownloadsModel.finished.contains(file.id)
        let iconURL = context.downloadsDirectory.appendingPathComponent(file.name)
        return HStack(spacing: 11) {
            Button {
                if selected { existingDownloadsModel.selected.remove(file.id) }
                else if !finished { existingDownloadsModel.selected.insert(file.id) }
            } label: {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(selected ? DownloadsEditorialPalette.cobalt : DownloadsEditorialPalette.muted.opacity(0.75))
                    .frame(width: 18)
            }
            .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 5))
            .disabled(finished || existingDownloadsModel.isBusy)
            .accessibilityLabel(String(
                format: SiloWellLocalization.text(
                    selected ? "downloads.editorial.selection.remove" : "downloads.editorial.selection.add",
                    locale: locale
                ),
                locale: locale,
                file.name
            ))

            Image(nsImage: NSWorkspace.shared.icon(forFile: iconURL.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)

            Text(file.name)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(file.name)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(SiloWellLocalization.bytes(file.size, locale: locale))
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(DownloadsEditorialPalette.muted)
                .lineLimit(1)

            let categoryTint = Self.editorialCategoryTint(for: file.category)
            let categorySymbol = categories.first(where: { $0.name == file.category })?.symbol ?? "folder.fill"
            HStack(spacing: 5) {
                Image(systemName: categorySymbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                Text(SiloWellLocalization.categoryName(for: file.category, locale: locale))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.96))
                    .lineLimit(1)
                if file.conflict {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(DownloadsEditorialPalette.coral)
                        .help(SiloWellLocalization.text("existing.conflict", locale: locale))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(categoryTint.opacity(0.32), in: Capsule())
            .overlay(Capsule().strokeBorder(categoryTint.opacity(0.62), lineWidth: 0.8))
        }
        .padding(.horizontal, 8)
        .frame(height: 46)
        .background(selected ? DownloadsEditorialPalette.paleBlue.opacity(0.68) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .bottom) { Rectangle().fill(DownloadsEditorialPalette.rule.opacity(0.45)).frame(height: 0.7) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("downloads.editorial.fileRow.\(file.id)")
    }

    private var editorialDestinations: some View {
        let countsByCategory = Dictionary(grouping: existingDownloadsModel.files, by: { $0.category }).mapValues { $0.count }
        let selectedCategory = existingDownloadsModel.files
            .first(where: { existingDownloadsModel.selected.contains($0.id) })?.category

        return VStack(alignment: .leading, spacing: 6) {
            Text(SiloWellLocalization.text("downloads.editorial.destinationsTitle", locale: locale))
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 8)
                .padding(.bottom, 6)

            ForEach(categories) { category in
                let count = countsByCategory[category.name] ?? 0
                let isHighlighted = editorialCategoryFilter == category.name || (editorialCategoryFilter == nil && selectedCategory == category.name)
                let isEnabled = count > 0 || DownloadsCategoryStatistics.existingDirectory(root: context.downloadsDirectory, category: category) != nil
                Button {
                    if count > 0 {
                        editorialCategoryFilter = (editorialCategoryFilter == category.name) ? nil : category.name
                    } else {
                        openCategory(category)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: category.symbol)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isHighlighted ? Color.accentColor : Color.secondary)
                            .frame(width: 17)
                        Text(SiloWellLocalization.categoryName(for: category.name, locale: locale))
                            .font(.system(size: 12.5, weight: isHighlighted ? .semibold : .medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(count)")
                            .font(.system(size: 12, weight: isHighlighted ? .bold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(isHighlighted ? Color.accentColor : (count > 0 ? Color.primary : Color.secondary.opacity(0.65)))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 33)
                    .background(
                        isHighlighted ? Color.accentColor.opacity(0.14) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 9))
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.65))
                .accessibilityIdentifier("downloads.editorial.destination.\(category.id)")
            }

            Spacer(minLength: 10)

            Button {
                if existingDownloadsModel.canSort {
                    Task {
                        await existingDownloadsModel.sortSelected()
                    }
                } else {
                    openWindow(id: "existing-downloads")
                }
            } label: {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    if existingDownloadsModel.isSorting {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text(locale.language.languageCode?.identifier == "ru" ? "Перемещение…" : "Moving…")
                            .font(.system(size: 13.5, weight: .bold))
                    } else {
                        Text(SiloWellLocalization.text("downloads.editorial.organize", locale: locale))
                            .font(.system(size: 14, weight: .semibold))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.white)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            existingDownloadsModel.isBusy || activeWatcher.automaticSortingSafetyIssueKey != nil
                                ? Color.accentColor.opacity(0.45)
                                : Color.accentColor.opacity(0.92)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 10))
            .disabled(existingDownloadsModel.isBusy || activeWatcher.automaticSortingSafetyIssueKey != nil)
            .accessibilityHint(SiloWellLocalization.text(context.isIsolatedTest ? "downloads.preview.sandboxSortHint" : "downloads.preview.sortHint", locale: locale))
            .accessibilityIdentifier("downloads.editorial.organize")
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .silowellGlassCard(cornerRadius: 20, interactive: false)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityIdentifier("downloads.editorial.destinations")
    }

    private func setAutomaticSorting(_ enabled: Bool) {
        guard !enabled || activeWatcher.automaticSortingSafetyIssueKey == nil else { return }
        activeWatcher.automaticSortingEnabled = enabled
        if enabled { activeWatcher.start() } else { activeWatcher.stop() }
    }

    private struct ParallelogramShape: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.width * 0.12, y: 0))
                path.addLine(to: CGPoint(x: rect.width, y: 0))
                path.addLine(to: CGPoint(x: rect.width * 0.88, y: rect.height))
                path.addLine(to: CGPoint(x: 0, y: rect.height))
                path.closeSubpath()
            }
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
                    .fill(ScreenshotDesignPalette.accent)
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

    private var screenshotOverview: some View {
        let totalFiles = categoryStatistics.values.reduce(0) { $0 + $1.fileCount }
        let totalBytes = categoryStatistics.values.reduce(Int64(0)) { $0 + $1.totalBytes }
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 23, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(
                        LinearGradient(
                            colors: [ScreenshotDesignPalette.navigationTint(for: .downloads), ScreenshotDesignPalette.accent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 1))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    Text(SiloWellLocalization.text("downloads.preview.folderTitle", locale: locale))
                        .font(.system(.title2, design: .rounded, weight: .semibold))
                    Label(screenshotDownloadsPath, systemImage: "folder")
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(context.downloadsDirectory.path)
                        .accessibilityIdentifier("downloads.design.folderPath")
                }

                Spacer(minLength: 16)

                HStack(spacing: 10) {
                    screenshotMetric("doc", value: SiloWellLocalization.fileCount(totalFiles, locale: locale))
                    screenshotMetric("externaldrive", value: SiloWellLocalization.bytes(totalBytes, locale: locale))
                }
            }

            Rectangle()
                .fill(ScreenshotDesignPalette.border(colorScheme))
                .frame(height: 1)
                .accessibilityHidden(true)

            ViewThatFits(in: .horizontal) {
                screenshotOverviewActions
                VStack(alignment: .leading, spacing: 10) {
                    screenshotSortExistingButton
                    screenshotAutomaticSortingButton
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ScreenshotDesignPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(ScreenshotDesignPalette.navigationPanelBorder(colorScheme), lineWidth: 1.25)
        }
        .accessibilityIdentifier("downloads.design.overview")
    }

    private var screenshotDownloadsPath: String {
        guard context.isIsolatedTest else { return "~/Downloads" }
        let projectPath = context.projectRoot.standardizedFileURL.path
        let downloadsPath = context.downloadsDirectory.standardizedFileURL.path
        guard downloadsPath.hasPrefix(projectPath + "/") else {
            return context.downloadsDirectory.lastPathComponent
        }
        return String(downloadsPath.dropFirst(projectPath.count + 1))
    }

    private func screenshotMetric(_ symbol: String, value: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(ScreenshotDesignPalette.accent)
                .accessibilityHidden(true)
            Text(value)
                .font(.system(.subheadline, design: .monospaced, weight: .medium))
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 13)
        .frame(height: 42)
        .background(ScreenshotDesignPalette.raised(colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ScreenshotDesignPalette.border(colorScheme), lineWidth: 1))
    }

    private var screenshotOverviewActions: some View {
        HStack(spacing: 12) {
            screenshotSortExistingButton
            Spacer(minLength: 12)
            screenshotAutomaticSortingButton
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var screenshotSortExistingButton: some View {
        Button {
            openWindow(id: "existing-downloads")
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 25, height: 25)
                    .accessibilityHidden(true)
                Text(SiloWellLocalization.text("downloads.preview.sortExisting", locale: locale))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 35)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(DownloadsPrimaryActionButtonStyle(isHovered: screenshotSortButtonHovered, reduceMotion: reduceMotion))
        .onHover { screenshotSortButtonHovered = $0 }
        .disabled(operationInProgress || activeWatcher.automaticSortingSafetyIssueKey != nil)
        .accessibilityHint(SiloWellLocalization.text(context.isIsolatedTest
            ? "downloads.preview.sandboxSortHint" : "downloads.preview.sortHint", locale: locale))
        .accessibilityIdentifier("downloads.sort.existing")
    }

    private var screenshotAutomaticSortingButton: some View {
        let isEnabled = activeWatcher.automaticSortingEnabled
        let isBlocked = activeWatcher.automaticSortingSafetyIssueKey != nil
        let statusKey = isBlocked
            ? "downloads.preview.sorting.blocked"
            : isEnabled ? "downloads.preview.sorting.active" : "downloads.preview.sorting.inactive"
        let tint: Color = isBlocked ? .orange : isEnabled ? .green : .secondary

        return Button {
            setAutomaticSorting(!isEnabled)
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(tint)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(SiloWellLocalization.text(statusKey, locale: locale))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(height: 35)
            .background(ScreenshotDesignPalette.raised(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(ScreenshotDesignPalette.navigationPanelBorder(colorScheme), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(ScreenshotNavigationButtonStyle(
            tint: tint,
            isSelected: isEnabled,
            isHovered: screenshotAutomaticSortingHovered,
            reduceMotion: reduceMotion
        ))
        .onHover { screenshotAutomaticSortingHovered = $0 }
        .disabled(isBlocked)
        .help(activeWatcher.automaticSortingSafetyIssueKey.map { SiloWellLocalization.text($0, locale: locale) }
              ?? SiloWellLocalization.text("downloads.automation.toggle.hint", locale: locale))
        .accessibilityIdentifier("downloads.automation.toggle")
    }

    private var screenshotCategories: some View {
        let populated = categories.filter { (categoryStatistics[$0.name]?.fileCount ?? 0) > 0 }.count
        let empty = max(0, categories.count - populated)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(format: SiloWellLocalization.text("downloads.preview.categoriesCount", locale: locale), locale: locale, categories.count))
                        .font(.title3.weight(.semibold))
                    Text(SiloWellLocalization.text("downloads.preview.categoriesHint", locale: locale))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 10)
                Text(String(format: SiloWellLocalization.text("downloads.preview.activeEmpty", locale: locale), locale: locale, populated, empty))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 128), spacing: 12), count: 3), spacing: 12) {
                ForEach(categories) { category in
                    categoryCard(category)
                }
            }
        }
        .accessibilityIdentifier("downloads.design.categories")
    }

    private var screenshotActivity: some View {
        let entries = sortHistorySource == .sandbox ? sandboxSortHistory : liveSortHistory
        let sizes = sortHistorySource == .sandbox ? sandboxSortHistorySizes : liveSortHistorySizes
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 4) {
                screenshotActivityTab("downloads.preview.history", count: entries.count, selected: !screenshotShowsDuplicates) {
                    screenshotShowsDuplicates = false
                }
                screenshotActivityTab("downloads.preview.duplicates", count: duplicateGroups.reduce(0) { $0 + $1.files.count }, selected: screenshotShowsDuplicates) {
                    screenshotShowsDuplicates = true
                }
            }
            .padding(4)
            .background(ScreenshotDesignPalette.canvas(colorScheme), in: RoundedRectangle(cornerRadius: 11))

            if screenshotShowsDuplicates {
                screenshotDuplicates
            } else {
                Text(SiloWellLocalization.text("downloads.preview.historyHint", locale: locale))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                historyEntries(entries: sortedHistoryEntries(entries, fileSizes: sizes), fileSizes: sizes,
                               realMode: sortHistorySource == .live)
                if let error = historyErrors[sortHistorySource == .live ? "real" : "sandbox"] {
                    Label(SiloWellLocalization.message(error, locale: locale), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                if context.isIsolatedTest {
                    DisclosureGroup("Независимые действия Undo/Redo") {
                        independentUndoRedoSection
                    }
                    .padding(.top, 4)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ScreenshotDesignPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(ScreenshotDesignPalette.border(colorScheme), lineWidth: 1))
        .accessibilityIdentifier("downloads.design.activity")
    }

    private func screenshotActivityTab(_ key: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("\(SiloWellLocalization.text(key, locale: locale)) · \(count)")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(selected ? ScreenshotDesignPalette.raised(colorScheme) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
    }

    private var screenshotDuplicates: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(SiloWellLocalization.text("downloads.preview.duplicatesHint", locale: locale))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button {
                    scanForDuplicates()
                } label: {
                    if isScanningForDuplicates { ProgressView().controlSize(.small) }
                    else { Label("Проверить дубликаты", systemImage: "doc.on.doc.magnifyingglass") }
                }
                .disabled(isScanningForDuplicates)
                Spacer(minLength: 0)
            }
            if let duplicateScanSummary {
                Text(SiloWellLocalization.message(duplicateScanSummary, locale: locale))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            ForEach(Array(duplicateGroups.enumerated()), id: \.element.id) { index, group in
                VStack(alignment: .leading, spacing: 7) {
                    Text(String(format: SiloWellLocalization.text("duplicates.group", locale: locale), locale: locale, index + 1,
                                SiloWellLocalization.bytes(group.size, locale: locale)))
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
            fileCountSummary: SiloWellLocalization.fileCount(statistics.fileCount, locale: locale),
            sizeSummary: SiloWellLocalization.bytes(statistics.totalBytes, locale: locale),
            extensionSummary: category.name == "Остальное"
                ? SiloWellLocalization.text("downloads.preview.otherExtensions", locale: locale)
                : category.extensionSummary,
            screenshotStyle: usesScreenshotLayout,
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

    private var editorialHistorySortMenu: some View {
        let selected = SortHistoryPreset.allCases.first { $0.order == historyOrder }
        let selectedTitleKey = selected?.titleKey ?? "history.newest"
        let options = SortHistoryPreset.allCases.map { preset in
            EditorialNativeMenuOption(
                id: preset.id,
                title: SiloWellLocalization.text(preset.titleKey, locale: locale),
                isSelected: selected == preset
            )
        }
        return EditorialNativeMenuButton(
            title: SiloWellLocalization.text(selectedTitleKey, locale: locale),
            options: options,
            height: 32,
            alignMenuTrailing: true
        ) { chosenID in
            if let preset = SortHistoryPreset.allCases.first(where: { $0.id == chosenID }) {
                historyOrder = preset.order
            }
        }
        .accessibilityLabel(SiloWellLocalization.text("history.sortBy", locale: locale))
        .accessibilityValue(SiloWellLocalization.text(selectedTitleKey, locale: locale))
        .accessibilityHint(SiloWellLocalization.text("history.sortMenu.hint", locale: locale))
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

    private func startLiveDirectoryObserver() {
        directoryObserver?.stop()
        let observer = DownloadsDirectoryObserver(directory: context.downloadsDirectory) {
            refreshCategoryStatistics()
            if usesScreenshotLayout {
                Task { await existingDownloadsModel.refresh() }
            }
            if appState.selectedDownloadsSubtab == .history {
                refreshHistory(realMode: !context.isIsolatedTest)
            }
        }
        observer.start()
        directoryObserver = observer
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
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(directory, configuration: configuration, completionHandler: nil)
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
            let startedAt = DispatchTime.now().uptimeNanoseconds
            let result = await Task.detached(priority: .utility) {
                DuplicateFileScanner.scan(in: downloadsDirectory)
            }.value

            let elapsed = DispatchTime.now().uptimeNanoseconds - startedAt
            let minimumVisualDuration: UInt64 = 380_000_000
            if elapsed < minimumVisualDuration {
                try? await Task.sleep(nanoseconds: minimumVisualDuration - elapsed)
            }

            duplicateGroups = result.groups
            duplicateExaminedCount = result.examinedFileCount
            let isRussian = locale.language.languageCode?.identifier == "ru"
            if result.groups.isEmpty {
                duplicateScanSummary = isRussian ? "Дубликатов не найдено" : "No duplicates found"
            } else {
                let count = result.groups.count
                duplicateScanSummary = isRussian
                    ? "Найдено совпадений: \(count)"
                    : "Matches found: \(count)"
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
                        onRequestManualRename: {
                            historyRenameEntry = entry
                            historyRenameInput = ""
                            isShowingHistoryRenameAlert = true
                        }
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
            onRequestManualRename: {}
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
                    if usesScreenshotLayout { Task { await existingDownloadsModel.refresh() } }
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
                    if usesScreenshotLayout { Task { await existingDownloadsModel.refresh() } }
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

        let refreshStartedAt = Date()
        isRefreshingHistory = true
        do {
            try process.run()
        } catch {
            isRefreshingHistory = false
            hasLoadedHistory = true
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
            let elapsed = Date().timeIntervalSince(refreshStartedAt)
            let remaining = max(0, 0.35 - elapsed)
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) {
                isRefreshingHistory = false
                hasLoadedHistory = true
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
    @State private var isCursorPushed = false
    @FocusState private var isFocused: Bool
    @AccessibilityFocusState(for: .voiceOver) private var isVoiceOverFocused: Bool

    let category: DownloadsCategory
    let statistics: String
    let fileCountSummary: String
    let sizeSummary: String
    let extensionSummary: String
    let screenshotStyle: Bool
    let isCelebrating: Bool
    let pulseSymbol: String
    let pulseArrived: Bool
    let locale: Locale
    let onOpen: () -> Void

    private var isFocusedOrVoiceOverFocused: Bool { isFocused || isVoiceOverFocused }

    private func setPointingHand(_ active: Bool) {
        isCursorPushed = false
    }

    var body: some View {
        Button(action: onOpen) {
            Group {
                if screenshotStyle {
                    screenshotCard
                } else {
                    standardCard
                }
            }
        }
        .buttonStyle(DownloadsCategoryCardButtonStyle())
        .focused($isFocused)
        .accessibilityFocused($isVoiceOverFocused)
        .focusable()
        .onHover { hovering in
            os_signpost(.event, log: DownloadsUISignposts.log, name: "Category hover")
            isHovered = hovering
            setPointingHand(hovering)
        }
        .onDisappear {
            setPointingHand(false)
        }
        .help(String(
            format: SiloWellLocalization.text("category.open", locale: locale),
            locale: locale,
            SiloWellLocalization.categoryName(for: category.name, locale: locale)
        ))
        .accessibilityLabel("\(SiloWellLocalization.categoryName(for: category.name, locale: locale)), \(statistics)")
        .accessibilityHint("Открывает существующую папку. Если папки нет, она не создаётся.")
    }

    private var standardCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                categoryIcon(size: 27)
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
        .background(category.tint.opacity((colorScheme == .dark ? 0.12 : 0.07) + (isHovered ? 0.055 : 0)), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(category.tint.opacity(isFocusedOrVoiceOverFocused ? 0.72 : (isHovered ? 0.42 : 0.10)), lineWidth: isFocusedOrVoiceOverFocused ? 2 : 1) }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .scaleEffect(isHovered && !reduceMotion ? 1.01 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.7), value: pulseArrived)
    }

    private var screenshotCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 9) {
                categoryIcon(size: 28)
                    .frame(width: 38, height: 38)
                    .background(category.tint.opacity(colorScheme == .dark ? 0.14 : 0.09), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(category.tint.opacity(0.14), lineWidth: 1))
                VStack(alignment: .leading, spacing: 3) {
                    Text(SiloWellLocalization.categoryName(for: category.name, locale: locale))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(extensionSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            Rectangle().fill(ScreenshotDesignPalette.border(colorScheme)).frame(height: 1)
            HStack {
                Text(fileCountSummary)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.82))
                Spacer(minLength: 6)
                Text(sizeSummary)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(category.tint)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 94, maxHeight: 94, alignment: .leading)
        .background(isHovered ? ScreenshotDesignPalette.raised(colorScheme) : ScreenshotDesignPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(isFocusedOrVoiceOverFocused ? ScreenshotDesignPalette.accent : ScreenshotDesignPalette.border(colorScheme).opacity(isHovered ? 1 : 0.8), lineWidth: isFocusedOrVoiceOverFocused ? 2 : 1))
        .contentShape(RoundedRectangle(cornerRadius: 13))
        .scaleEffect(isHovered && !reduceMotion ? 1.01 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovered)
    }

    private func categoryIcon(size: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Image(systemName: category.symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(category.tint)
                .frame(width: size, height: size)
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
    }
}

private struct DownloadsPrimaryActionButtonStyle: ButtonStyle {
    let isHovered: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let accent = ScreenshotDesignPalette.navigationTint(for: .downloads)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return configuration.label
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 35)
            .background {
                shape.fill(
                    LinearGradient(
                        colors: [accent, accent.opacity(0.82)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            }
            .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 1))
            .shadow(color: accent.opacity(isHovered ? 0.24 : 0.14), radius: isHovered ? 7 : 4, x: 0, y: 2)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : (isHovered && !reduceMotion ? 1.01 : 1))
            .offset(y: configuration.isPressed && !reduceMotion ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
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

private enum EditorialDownloadsTab {
    case files
    case history
    case duplicates
}

enum SortHistorySource: Equatable { case live, sandbox }

struct DownloadsDisclosureState: Equatable {
    var duplicatesExpanded = false
    var sortHistoryExpanded = false

    mutating func toggleDuplicates() { duplicatesExpanded.toggle() }
    mutating func toggleSortHistory() { sortHistoryExpanded.toggle() }
}
