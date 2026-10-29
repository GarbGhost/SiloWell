import AppKit
import Combine
import Foundation

struct AppsInventoryItem: Identifiable, Equatable, Sendable {
    let path: String
    let bundleIdentifier: String
    let displayName: String
    let version: String
    let sourcePath: String

    var id: String { path }
}

enum AppsInventoryPresentation {
    static func displayPath(_ path: String, relativeTo sourcePath: String) -> String {
        let appPath = URL(fileURLWithPath: path).standardizedFileURL.path
        let source = URL(fileURLWithPath: sourcePath).standardizedFileURL.path
        let prefix = source == "/" ? source : source + "/"
        guard appPath.hasPrefix(prefix) else {
            return URL(fileURLWithPath: appPath).lastPathComponent
        }
        return String(appPath.dropFirst(prefix.count))
    }
}

struct AppsInventoryIssue: Equatable, Sendable {
    let path: String
    let message: String
}

struct AppsInventoryResult: Equatable, Sendable {
    let items: [AppsInventoryItem]
    let issues: [AppsInventoryIssue]
}

enum AppsInventorySearch {
    static func filter(_ items: [AppsInventoryItem], query: String) -> [AppsInventoryItem] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.displayName.localizedStandardContains(query)
                || $0.bundleIdentifier.localizedStandardContains(query)
                || $0.path.localizedStandardContains(query)
        }
    }
}

enum AppsInventoryRoots {
    static func locations(
        isTestMode: Bool,
        sandboxRoot: URL?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> [URL] {
        if isTestMode {
            guard let sandboxRoot else { return [] }
            guard sandboxRoot.path.contains("/Tests/DownloadsSandbox/")
                    || sandboxRoot.path.hasSuffix("/Tests/DownloadsSandbox") else { return [] }
            let fixtures = sandboxRoot.appendingPathComponent("AppsInventoryReview/Fixtures", isDirectory: true)
            guard fixtures.standardizedFileURL == fixtures,
                  fixtures.resolvingSymlinksInPath().standardizedFileURL == fixtures.standardizedFileURL else { return [] }
            return [fixtures]
        }

        var roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        ]
        let userApplications = homeDirectory.appendingPathComponent("Applications", isDirectory: true)
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: userApplications.path, isDirectory: &isDirectory), isDirectory.boolValue {
            roots.append(userApplications)
        }
        return roots
    }
}

enum AppsInventoryScanner {
    typealias DirectoryReader = (URL) throws -> [URL]

    static func scan(
        roots: [URL],
        locale: Locale = .current,
        isCancelled: () -> Bool = { false },
        utilitiesRoots: Set<String> = ["/System/Applications"],
        directoryReader: DirectoryReader = { url in
            try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        }
    ) -> AppsInventoryResult {
        let fileManager = FileManager.default
        var itemsByPath: [String: AppsInventoryItem] = [:]
        var issues: [AppsInventoryIssue] = []

        for root in roots {
            if isCancelled() { break }
            var rootIsDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: root.path, isDirectory: &rootIsDirectory) else {
                issues.append(AppsInventoryIssue(path: root.path, message: "apps.error.unavailable"))
                continue
            }
            guard rootIsDirectory.boolValue, !isSymbolicLink(root),
                  let canonicalRoot = canonicalDirectory(root) else {
                issues.append(AppsInventoryIssue(path: root.path, message: "apps.error.unsafe"))
                continue
            }

            do {
                let children = try directoryReader(root)
                for child in children {
                    if isCancelled() { break }
                    if child.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                        addApp(child, sourceRoot: root, canonicalRoot: canonicalRoot, locale: locale,
                               fileManager: fileManager, items: &itemsByPath, issues: &issues)
                    } else if utilitiesRoots.contains(root.path),
                              child.lastPathComponent == "Utilities",
                              isDirectory(child), !isSymbolicLink(child) {
                        guard let canonicalUtilities = canonicalDirectory(child),
                              isContained(canonicalUtilities, by: canonicalRoot) else {
                            issues.append(AppsInventoryIssue(path: child.path, message: "apps.error.unsafe"))
                            continue
                        }
                        scanUtilities(child, canonicalUtilities: canonicalUtilities,
                                      sourceRoot: root, locale: locale,
                                      fileManager: fileManager, isCancelled: isCancelled,
                                      directoryReader: directoryReader,
                                      items: &itemsByPath, issues: &issues)
                    }
                }
            } catch {
                issues.append(AppsInventoryIssue(path: root.path, message: "apps.error.read"))
            }
        }

        let items = itemsByPath.values.sorted { lhs, rhs in
            let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
            if order != .orderedSame { return order == .orderedAscending }
            if lhs.bundleIdentifier != rhs.bundleIdentifier { return lhs.bundleIdentifier < rhs.bundleIdentifier }
            return lhs.path < rhs.path
        }
        return AppsInventoryResult(items: items, issues: issues.sorted { $0.path < $1.path })
    }

    private static func scanUtilities(
        _ utilities: URL,
        canonicalUtilities: URL,
        sourceRoot: URL,
        locale: Locale,
        fileManager: FileManager,
        isCancelled: () -> Bool,
        directoryReader: DirectoryReader,
        items: inout [String: AppsInventoryItem],
        issues: inout [AppsInventoryIssue]
    ) {
        do {
            for child in try directoryReader(utilities) {
                if isCancelled() { return }
                if child.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                    addApp(child, sourceRoot: utilities, canonicalRoot: canonicalUtilities, locale: locale,
                           fileManager: fileManager, items: &items, issues: &issues)
                }
            }
        } catch {
            issues.append(AppsInventoryIssue(path: utilities.path, message: "apps.error.read"))
        }
    }

    private static func addApp(
        _ appURL: URL,
        sourceRoot: URL,
        canonicalRoot: URL,
        locale: Locale,
        fileManager: FileManager,
        items: inout [String: AppsInventoryItem],
        issues: inout [AppsInventoryIssue]
    ) {
        guard isDirectory(appURL), !isSymbolicLink(appURL),
              let canonicalApp = canonicalDirectory(appURL), isContained(canonicalApp, by: canonicalRoot) else {
            issues.append(AppsInventoryIssue(path: appURL.path, message: "apps.error.unsafe"))
            return
        }
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard !isSymbolicLink(infoURL),
              isContained(infoURL.resolvingSymlinksInPath().standardizedFileURL, by: canonicalApp),
              let data = try? Data(contentsOf: infoURL),
              let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let identifier = nonEmptyString(plist["CFBundleIdentifier"]) else {
            issues.append(AppsInventoryIssue(path: appURL.path, message: "apps.error.metadata"))
            return
        }

        let localization = localizedInfoPlist(in: appURL, locale: locale)
        let name = nonEmptyString(localization["CFBundleDisplayName"])
            ?? nonEmptyString(plist["CFBundleDisplayName"])
            ?? nonEmptyString(localization["CFBundleName"])
            ?? nonEmptyString(plist["CFBundleName"])
            ?? appURL.deletingPathExtension().lastPathComponent
        let version = nonEmptyString(plist["CFBundleShortVersionString"])
            ?? nonEmptyString(plist["CFBundleVersion"])
            ?? "—"
        let path = canonicalApp.path
        guard items[path] == nil else { return }
        items[path] = AppsInventoryItem(path: path, bundleIdentifier: identifier, displayName: name,
                                        version: version, sourcePath: sourceRoot.path)
    }

    private static func localizedInfoPlist(in appURL: URL, locale: Locale) -> [String: Any] {
        var language = locale.language.languageCode?.identifier ?? locale.identifier.split(separator: "_").first.map(String.init) ?? "en"
        if language.isEmpty { language = "en" }
        for localization in [language, "Base"] {
            let file = appURL.appendingPathComponent("Contents/Resources/\(localization).lproj/InfoPlist.strings")
            guard let values = NSDictionary(contentsOf: file) as? [String: Any] else { continue }
            return values
        }
        return [:]
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private static func canonicalDirectory(_ url: URL) -> URL? {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        return isContained(resolved, by: resolved.deletingLastPathComponent()) ? resolved : nil
    }

    private static func isContained(_ candidate: URL, by parent: URL) -> Bool {
        let childPath = candidate.standardizedFileURL.path
        let parentPath = parent.standardizedFileURL.path
        return childPath == parentPath || childPath.hasPrefix(parentPath.hasSuffix("/") ? parentPath : parentPath + "/")
    }
}

@MainActor
final class AppsInventoryModel: ObservableObject {
    @Published private(set) var items: [AppsInventoryItem] = []
    @Published private(set) var issues: [AppsInventoryIssue] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var loadError: AppsInventoryIssue?

    private let roots: [URL]
    private let scannerWasInjected: Bool
    private let scanner: @Sendable ([URL], Locale, @escaping () -> Bool) -> AppsInventoryResult
    private var refreshTask: Task<Void, Never>?
    private var generation = 0

    init(
        isTestMode: Bool,
        sandboxRoot: URL?,
        scanner: (@Sendable ([URL], Locale, @escaping () -> Bool) -> AppsInventoryResult)? = nil
    ) {
        roots = AppsInventoryRoots.locations(isTestMode: isTestMode, sandboxRoot: sandboxRoot)
        scannerWasInjected = scanner != nil
        self.scanner = scanner ?? { roots, locale, isCancelled in
            let utilitiesRoots = isTestMode ? Set(roots.map(\.path)) : Set(["/System/Applications"])
            return AppsInventoryScanner.scan(roots: roots, locale: locale,
                                             isCancelled: isCancelled, utilitiesRoots: utilitiesRoots)
        }
    }

    func refresh(locale: Locale) {
        generation += 1
        let requestedGeneration = generation
        refreshTask?.cancel()
        isLoading = true
        loadError = nil
        let scanner = self.scanner
        let scannerWasInjected = self.scannerWasInjected
        refreshTask = Task { [weak self, roots] in
            let worker = Task.detached(priority: .userInitiated) {
                guard !roots.isEmpty || scannerWasInjected else {
                    return AppsInventoryResult(
                        items: [],
                        issues: [AppsInventoryIssue(path: "", message: "apps.error.noSources")]
                    )
                }
                return scanner(roots, locale, { Task.isCancelled })
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.generation == requestedGeneration else { return }
            let failedWithoutResults = result.items.isEmpty && !result.issues.isEmpty
            if !failedWithoutResults || self.items.isEmpty {
                self.items = result.items
            }
            self.issues = result.issues
            self.loadError = failedWithoutResults ? result.issues.first : nil
            self.hasLoaded = true
            self.isLoading = false
        }
    }

    func cancelRefresh() {
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        isLoading = false
    }
}

@MainActor
final class AppsIconCache {
    static let shared = AppsIconCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() { cache.countLimit = 96 }

    func icon(at path: String) -> NSImage {
        if let cached = cache.object(forKey: path as NSString) { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 36, height: 36)
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}
