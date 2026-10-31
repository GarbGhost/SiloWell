import Foundation

enum AppsSectionSortKey: String, CaseIterable, Identifiable, Sendable {
    case name, addedDate, size
    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .name: "apps.sort.key.name"
        case .addedDate: "apps.sort.key.addedDate"
        case .size: "apps.sort.key.size"
        }
    }
}

enum AppsSectionSortDirection: Equatable, Sendable {
    case ascending, descending
}

struct AppsSectionSortState: Equatable, Sendable {
    var key: AppsSectionSortKey = .name
    var direction: AppsSectionSortDirection = .ascending

    mutating func select(_ key: AppsSectionSortKey) {
        guard self.key != key else { return }
        self.key = key
        direction = key == .name ? .ascending : .descending
    }

    mutating func toggleDirection() {
        direction = direction == .ascending ? .descending : .ascending
    }
}

struct AppsSortMetadata: Equatable, Sendable {
    let addedDate: Date?
    let sizeBytes: Int64?
}

enum AppsSectionSorting {
    static func sorted(_ items: [AppsInventoryItem], state: AppsSectionSortState,
                       metadata: [String: AppsSortMetadata]) -> [AppsInventoryItem] {
        items.sorted { lhs, rhs in
            let left = metadata[lhs.id]
            let right = metadata[rhs.id]
            switch state.key {
            case .name:
                let comparison = lhs.displayName.localizedStandardCompare(rhs.displayName)
                if comparison != .orderedSame { return directed(comparison, direction: state.direction) }
            case .addedDate:
                switch (left?.addedDate, right?.addedDate) {
                case let (l?, r?) where l != r:
                    return state.direction == .descending ? l > r : l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            case .size:
                switch (left?.sizeBytes, right?.sizeBytes) {
                case let (l?, r?) where l != r:
                    return state.direction == .descending ? l > r : l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            }
            let name = lhs.displayName.localizedStandardCompare(rhs.displayName)
            if name != .orderedSame { return name == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private static func directed(_ comparison: ComparisonResult, direction: AppsSectionSortDirection) -> Bool {
        direction == .ascending ? comparison == .orderedAscending : comparison == .orderedDescending
    }
}

/// Reads only metadata and regular-file sizes beneath the exact inventory and Homebrew roots
/// supplied by the caller. Symlinks are never followed. Test callers must supply sandbox roots.
enum AppsSortMetadataScanner {
    struct Roots: Sendable {
        let applicationRoots: [URL]
        let cellarRoot: URL?
        let caskroomRoot: URL?
        let sandboxRoot: URL?
        let isTestMode: Bool
    }

    static func roots(isTestMode: Bool, appsRealInventoryReview: Bool = false,
                      appsSyntheticReview: Bool = false,
                      sandboxRoot: URL?, applicationRoots: [URL]) -> Roots {
        if appsSyntheticReview {
            let fixtureRoot = sandboxRoot?.appendingPathComponent("AppsInventoryReview/Fixtures", isDirectory: true)
            return Roots(applicationRoots: fixtureRoot.map { [$0] } ?? [],
                         cellarRoot: fixtureRoot?.appendingPathComponent("Homebrew/Cellar", isDirectory: true),
                         caskroomRoot: fixtureRoot?.appendingPathComponent("Homebrew/Caskroom", isDirectory: true),
                         sandboxRoot: sandboxRoot, isTestMode: true)
        }
        if isTestMode && !appsRealInventoryReview {
            guard let sandboxRoot else {
                return Roots(applicationRoots: [], cellarRoot: nil, caskroomRoot: nil,
                             sandboxRoot: nil, isTestMode: true)
            }
            let fixtureRoot = sandboxRoot.appendingPathComponent("AppsInventoryReview/Fixtures", isDirectory: true)
            return Roots(applicationRoots: [fixtureRoot],
                         cellarRoot: fixtureRoot.appendingPathComponent("Homebrew/Cellar", isDirectory: true),
                         caskroomRoot: fixtureRoot.appendingPathComponent("Homebrew/Caskroom", isDirectory: true),
                         sandboxRoot: sandboxRoot, isTestMode: true)
        }
        let brew = AppsPackageManagerReader.findExecutable("brew")
        let prefix = brew.flatMap(AppsPackageManagerReader.brewPrefix(for:))
        return Roots(applicationRoots: applicationRoots,
                     cellarRoot: prefix?.appendingPathComponent("Cellar", isDirectory: true),
                     caskroomRoot: prefix?.appendingPathComponent("Caskroom", isDirectory: true),
                     sandboxRoot: nil, isTestMode: false)
    }

    static func scan(items: [AppsInventoryItem], roots: Roots,
                     fileManager: FileManager = .default,
                     isCancelled: @Sendable () -> Bool = { false }) -> [String: AppsSortMetadata] {
        guard !roots.isTestMode || roots.sandboxRoot != nil else { return [:] }
        var result: [String: AppsSortMetadata] = [:]
        var applicationMetadata: [String: AppsSortMetadata] = [:]
        for item in items where item.kind == .macOSApplication {
            guard !isCancelled() else { return result }
            guard let allowedRoot = roots.applicationRoots.first(where: { item.path.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/") }),
                  let metadata = appMetadata(item, allowedRoot: allowedRoot, roots: roots,
                                             fileManager: fileManager, isCancelled: isCancelled) else { continue }
            result[item.id] = metadata
            applicationMetadata[item.id] = metadata
        }

        for item in items where item.kind == .homebrewFormula || item.kind == .homebrewCask {
            guard !isCancelled() else { return result }
            guard let identifier = item.managerIdentifier else { continue }
            if item.kind == .homebrewCask {
                let linked = items.filter {
                    $0.kind == .macOSApplication && $0.installationManager == .homebrewCask
                        && $0.managerIdentifier == identifier
                }
                if linked.count == 1, let appMetadata = applicationMetadata[linked[0].id] {
                    result[item.id] = appMetadata
                    continue
                }
                if !linked.isEmpty { continue }
            }
            let rawToken = item.kind == .homebrewCask && identifier.hasPrefix("homebrew:cask:")
                ? String(identifier.dropFirst("homebrew:cask:".count))
                : (identifier.split(separator: "/").last.map(String.init) ?? identifier)
            guard let token = safeToken(rawToken),
                  let installed = installedDirectories(for: item, token: token, roots: roots, fileManager: fileManager) else { continue }
            let dates = installed.compactMap { addedDate(at: $0, fileManager: fileManager) }
            let date: Date? = item.kind == .homebrewFormula ? dates.max() : (dates.count == 1 ? dates.first : nil)
            let sizes = installed.map { directorySize(at: $0, fileManager: fileManager) }
            let size: Int64? = sizes.allSatisfy { $0 != nil }
                ? sizes.compactMap { $0 }.reduce(Int64(0), +) : nil
            let packageMetadata = AppsSortMetadata(addedDate: date, sizeBytes: size)

            if item.kind == .homebrewCask { result[item.id] = packageMetadata }
            else { result[item.id] = packageMetadata }
        }
        return result
    }

    private static func appMetadata(_ item: AppsInventoryItem, allowedRoot: URL, roots: Roots,
                                    fileManager: FileManager, isCancelled: @Sendable () -> Bool) -> AppsSortMetadata? {
        let root = allowedRoot.standardizedFileURL
        let app = URL(fileURLWithPath: item.path).standardizedFileURL
        guard app.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
              safeDirectory(root, sandbox: roots.sandboxRoot, testMode: roots.isTestMode, fileManager: fileManager),
              safeDirectory(app, sandbox: roots.sandboxRoot, testMode: roots.isTestMode, fileManager: fileManager),
              isContained(app, by: root),
              let size = directorySize(at: app, fileManager: fileManager, isCancelled: isCancelled) else { return nil }
        return AppsSortMetadata(addedDate: addedDate(at: app, fileManager: fileManager), sizeBytes: size)
    }

    private static func installedDirectories(for item: AppsInventoryItem, token: String, roots: Roots,
                                             fileManager: FileManager) -> [URL]? {
        let base: URL?
        switch item.kind {
        case .homebrewFormula: base = roots.cellarRoot
        case .homebrewCask: base = roots.caskroomRoot
        default: return nil
        }
        guard let base, safeDirectory(base, sandbox: roots.sandboxRoot, testMode: roots.isTestMode, fileManager: fileManager) else { return nil }
        let tokenDirectory = base.appendingPathComponent(token, isDirectory: true)
        guard safeDirectory(tokenDirectory, sandbox: roots.sandboxRoot, testMode: roots.isTestMode, fileManager: fileManager) else { return nil }
        let versions = item.version.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !versions.isEmpty, versions.allSatisfy({ safeToken($0) != nil }) else { return nil }
        let directories = versions.map { tokenDirectory.appendingPathComponent($0, isDirectory: true) }
        guard directories.allSatisfy({ safeDirectory($0, sandbox: roots.sandboxRoot, testMode: roots.isTestMode, fileManager: fileManager) }) else { return nil }
        return directories
    }

    private static func directorySize(at directory: URL, fileManager: FileManager,
                                      isCancelled: @Sendable () -> Bool = { false }) -> Int64? {
        guard (try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isDirectory) == true,
              (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
        var pending = [directory]
        var total: Int64 = 0
        while let current = pending.popLast() {
            if isCancelled() { return nil }
            guard let children = try? fileManager.contentsOfDirectory(at: current,
                    includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                    options: []) else { return nil }
            for child in children {
                if isCancelled() { return nil }
                guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return nil }
                if values.isSymbolicLink == true { continue }
                if values.isDirectory == true { pending.append(child) }
                else if values.isRegularFile == true, let size = values.fileSize {
                    let (next, overflow) = total.addingReportingOverflow(Int64(size))
                    guard !overflow else { return nil }
                    total = next
                }
            }
        }
        return total
    }

    private static func addedDate(at url: URL, fileManager: FileManager) -> Date? {
        guard (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) != .typeSymbolicLink else { return nil }
        return try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
    }

    private static func safeDirectory(_ url: URL, sandbox: URL?, testMode: Bool, fileManager: FileManager) -> Bool {
        let standardized = url.standardizedFileURL
        guard !isSymbolicLink(standardized, fileManager: fileManager),
              (try? standardized.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
        if testMode {
            guard let sandbox else { return false }
            let sandboxPath = sandbox.standardizedFileURL.path
            guard standardized.path.hasPrefix(sandboxPath.hasSuffix("/") ? sandboxPath : sandboxPath + "/") else { return false }
        }
        return standardized.resolvingSymlinksInPath().standardizedFileURL == standardized
    }

    private static func isContained(_ child: URL, by root: URL) -> Bool {
        child.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/")
    }

    private static func isSymbolicLink(_ url: URL, fileManager: FileManager) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    private static func safeToken(_ value: String) -> String? {
        guard value.range(of: #"^[A-Za-z0-9][A-Za-z0-9+._-]*$"#, options: .regularExpression) != nil,
              value != ".", value != ".." else { return nil }
        return value
    }
}
