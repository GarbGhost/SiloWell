import Foundation
import Darwin

/// Selects one Downloads root for the entire feature before any I/O starts.
struct DownloadsRuntimeContext {
    enum Mode: Equatable {
        case regular
        case isolatedTest
    }

    let mode: Mode
    let projectRoot: URL
    let downloadsDirectory: URL
    let dataDirectory: URL
    let temporaryDirectory: URL
    let sorterScript: URL

    var sandboxRoot: URL {
        projectRoot.appendingPathComponent("Tests/DownloadsSandbox", isDirectory: true)
    }

    var isIsolatedTest: Bool { mode == .isolatedTest }

    static let testModeArgument = "--downloads-test-mode"

    static func launch(
        arguments: [String] = CommandLine.arguments,
        configuration: SiloWellLaunchConfiguration? = nil,
        resourcesDirectory: URL? = Bundle.main.resourceURL,
        regularDataDirectory: URL? = nil
    ) throws -> DownloadsRuntimeContext {
        let configuration = try configuration ?? SiloWellLaunchConfiguration.resolve(
            arguments: arguments, bundleURL: Bundle.main.bundleURL, info: Bundle.main.infoDictionary ?? [:])
        let bundledScript = resourcesDirectory.flatMap(bundledSorter(in:))
        // Xcode's standalone Swift package executable does not embed the repository-level
        // Engine directory. Permit a source-tree fallback only in explicitly isolated mode;
        // installed and ordinary launches must always use the Engine bundled in the app.
        let sourceTreeScript = configuration.isIsolatedTest
            ? sourceTreeSorter(in: configuration.projectRoot)
            : nil
        guard let script = bundledScript ?? sourceTreeScript else {
            throw ContextError.engineUnavailable
        }
        if configuration.isIsolatedTest {
            return try isolatedTest(projectRoot: configuration.projectRoot, sorterScript: script)
        }
        guard let regularDataDirectory else {
            throw ContextError.regularStorageUnavailable
        }
        return regular(projectRoot: configuration.projectRoot, sorterScript: script,
                       dataDirectory: regularDataDirectory)
    }

    static func bundledSorter(in resourcesDirectory: URL) -> URL? {
        let engine = resourcesDirectory.appendingPathComponent("Engine", isDirectory: true)
        let script = engine.appendingPathComponent("sort.py")
        guard requiredEngineScripts.allSatisfy({
            FileManager.default.isReadableFile(atPath: engine.appendingPathComponent($0).path)
        }) else {
            return nil
        }
        return script
    }

    static func sourceTreeSorter(in projectRoot: URL) -> URL? {
        let project = projectRoot.standardizedFileURL
        guard project.resolvingSymlinksInPath().standardizedFileURL == project else { return nil }
        var projectInfo = stat()
        guard lstat(project.path, &projectInfo) == 0,
              (projectInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { return nil }

        let engine = project.appendingPathComponent("Engine", isDirectory: true)
        guard engine.resolvingSymlinksInPath().standardizedFileURL == engine else { return nil }
        var engineInfo = stat()
        guard lstat(engine.path, &engineInfo) == 0,
              (engineInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { return nil }

        for name in requiredEngineScripts {
            let script = engine.appendingPathComponent(name)
            guard script.resolvingSymlinksInPath().standardizedFileURL == script else { return nil }
            var fileInfo = stat()
            guard lstat(script.path, &fileInfo) == 0,
                  (fileInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  FileManager.default.isReadableFile(atPath: script.path) else { return nil }
        }
        return engine.appendingPathComponent("sort.py")
    }

    private static let requiredEngineScripts = [
        "sort.py", "rename_journal.py", "safe_rename.py", "independent_history.py", "operation_lock.py",
        "metadata_reader.py", "download_origin.py", "filename_analyzer.py",
        "name_generator.py", "rename_policy.py"
    ]

    static func regular(
        projectRoot: URL,
        sorterScript: URL? = nil,
        bundleResourcesDirectory: URL? = Bundle.main.resourceURL,
        downloadsDirectory: URL? = nil,
        dataDirectory: URL,
        temporaryDirectory: URL? = nil
    ) -> DownloadsRuntimeContext {
        let project = projectRoot.standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser
        return DownloadsRuntimeContext(
            mode: .regular,
            projectRoot: project,
            downloadsDirectory: downloadsDirectory ?? home.appendingPathComponent("Downloads", isDirectory: true),
            dataDirectory: dataDirectory,
            temporaryDirectory: temporaryDirectory ?? FileManager.default.temporaryDirectory,
            sorterScript: sorterScript
                ?? bundleResourcesDirectory.map { $0.appendingPathComponent("Engine/sort.py") }
                ?? URL(fileURLWithPath: "/dev/null/Engine/sort.py")
        )
    }

    static func isolatedTest(projectRoot: URL, sorterScript: URL? = nil) throws -> DownloadsRuntimeContext {
        let fm = FileManager.default
        guard !projectRoot.pathComponents.contains("..") else {
            throw ContextError.unsafePath(projectRoot.path)
        }
        let project = projectRoot.standardizedFileURL
        guard project.resolvingSymlinksInPath().standardizedFileURL == project else {
            throw ContextError.unsafePath(project.path)
        }
        let sandbox = project.appendingPathComponent("Tests/DownloadsSandbox", isDirectory: true)
        try validateNoSymlinkComponents(sandbox, stoppingAt: project)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
        let resolvedProject = project.resolvingSymlinksInPath().standardizedFileURL
        let resolvedSandbox = sandbox.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedSandbox == resolvedProject.appendingPathComponent("Tests/DownloadsSandbox", isDirectory: true) else {
            throw ContextError.unsafePath(sandbox.path)
        }

        let downloads = sandbox.appendingPathComponent("Downloads", isDirectory: true)
        let data = sandbox.appendingPathComponent("Data", isDirectory: true)
        let temporary = sandbox.appendingPathComponent("Temp", isDirectory: true)
        for directory in [downloads, data, temporary] {
            try validateNoSymlinkComponents(directory, stoppingAt: sandbox)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            guard directory.resolvingSymlinksInPath().standardizedFileURL
                    == resolvedSandbox.appendingPathComponent(directory.lastPathComponent, isDirectory: true) else {
                throw ContextError.unsafePath(directory.path)
            }
        }
        return DownloadsRuntimeContext(
            mode: .isolatedTest,
            projectRoot: resolvedProject,
            downloadsDirectory: downloads,
            dataDirectory: data,
            temporaryDirectory: temporary,
            sorterScript: sorterScript ?? project.appendingPathComponent("Engine/sort.py")
        )
    }

    func validate(_ candidate: URL) -> Bool {
        guard isIsolatedTest else { return true }
        let expected = [downloadsDirectory, dataDirectory, temporaryDirectory]
        guard !candidate.pathComponents.contains(".."),
              candidate.standardizedFileURL.path == candidate.path,
              (try? Self.validateNoSymlinkComponents(candidate, stoppingAt: downloadsDirectory.deletingLastPathComponent())) != nil else {
            return false
        }
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        return expected.contains { $0.resolvingSymlinksInPath().standardizedFileURL == resolved }
    }

    private static func validateNoSymlinkComponents(_ target: URL, stoppingAt root: URL) throws {
        let root = root.standardizedFileURL
        let target = target.standardizedFileURL
        guard target.path.hasPrefix(root.path + "/"),
              !target.pathComponents.contains("..") else {
            throw ContextError.unsafePath(target.path)
        }
        var current = root
        for component in target.pathComponents.dropFirst(root.pathComponents.count) {
            current.appendPathComponent(component)
            var info = stat()
            if lstat(current.path, &info) == 0,
               (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK) {
                throw ContextError.unsafePath(current.path)
            }
        }
    }

    enum ContextError: LocalizedError {
        case unsafePath(String)
        case engineUnavailable
        case regularStorageUnavailable
        var errorDescription: String? {
            switch self {
            case .unsafePath(let path): return "Отказано: путь тестовой песочницы небезопасен: \(path)"
            case .engineUnavailable: return "В приложении SiloWell отсутствует встроенный Python Engine или его ресурсы. Переустановите приложение из проверенной сборки."
            case .regularStorageUnavailable: return "Отказано: безопасное хранилище Downloads не выбрано."
            }
        }
    }
}
