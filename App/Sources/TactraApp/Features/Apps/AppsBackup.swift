import Foundation

struct AppsBackupEntry: Codable, Equatable, Sendable {
    let name: String
    let bundleIdentifier: String?
    let version: String
    var kind: AppsInventoryKind? = nil
    var managerIdentifier: String? = nil
    var installationManager: AppsInventoryKind? = nil
}

struct AppsBackupDocument: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let createdAt: Date
    let applications: [AppsBackupEntry]
}

/// Ephemeral presentation state for an imported comparison. The selected URL is
/// never retained or serialized; only its final path component is shown.
struct AppsBackupImport: Identifiable, Equatable {
    let id = UUID()
    let document: AppsBackupDocument
    let fileName: String

    init(document: AppsBackupDocument, fileName: String) {
        self.document = document
        let safeName = URL(fileURLWithPath: fileName).lastPathComponent
        self.fileName = safeName.isEmpty ? "SiloWell-Apps-Backup.json" : safeName
    }
}

struct AppsBackupComparisonState: Equatable {
    var imported: AppsBackupImport?

    mutating func present(document: AppsBackupDocument, fileName: String) {
        imported = AppsBackupImport(document: document, fileName: fileName)
    }

    mutating func close() {
        imported = nil
    }
}

struct AppsBackupNavigationState: Equatable {
    enum Section: String, CaseIterable, Identifiable {
        case macOS
        case packages
        var id: String { rawValue }
    }

    private(set) var section: Section = .macOS

    mutating func select(_ section: Section) {
        self.section = section
    }
}

enum AppsBackupError: String, Error {
    case invalid, unsupported, tooLarge, unsafePath, io
    var localizationKey: String { "apps.backup.error.\(rawValue)" }
}

enum AppsBackupCodec {
    static let maxBytes = 8 * 1024 * 1024
    static let maxEntries = 10_000
    static let maxStringBytes = 2_048

    static func document(items: [AppsInventoryItem], date: Date = Date()) throws -> AppsBackupDocument {
        try validated(AppsBackupDocument(schemaVersion: 2, createdAt: date, applications: items.filter {
            !AppsSystemApplicationPolicy.shouldExclude(path: $0.path, bundleIdentifier: $0.bundleIdentifier)
        }.map {
            AppsBackupEntry(name: $0.displayName, bundleIdentifier: $0.bundleIdentifier.isEmpty ? nil : $0.bundleIdentifier,
                            version: $0.version, kind: $0.kind, managerIdentifier: $0.managerIdentifier,
                            installationManager: $0.installationManager)
        }))
    }

    static func encode(_ document: AppsBackupDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(validated(document))
        guard data.count <= maxBytes else { throw AppsBackupError.tooLarge }
        return data
    }

    static func decode(_ data: Data) throws -> AppsBackupDocument {
        guard data.count <= maxBytes else { throw AppsBackupError.tooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try validated(decoder.decode(AppsBackupDocument.self, from: data)) }
        catch let error as AppsBackupError { throw error }
        catch { throw AppsBackupError.invalid }
    }

    private static func validated(_ document: AppsBackupDocument) throws -> AppsBackupDocument {
        guard [1, 2].contains(document.schemaVersion) else { throw AppsBackupError.unsupported }
        guard document.applications.count <= maxEntries else { throw AppsBackupError.tooLarge }
        let entries = try document.applications.map { entry in
            AppsBackupEntry(name: try string(entry.name),
                            bundleIdentifier: try entry.bundleIdentifier.map { try string($0) },
                            version: try string(entry.version), kind: entry.kind,
                            managerIdentifier: try entry.managerIdentifier.map { try string($0) },
                            installationManager: entry.installationManager)
        }.sorted {
            if $0.name != $1.name { return $0.name < $1.name }
            if $0.bundleIdentifier != $1.bundleIdentifier { return ($0.bundleIdentifier ?? "") < ($1.bundleIdentifier ?? "") }
            if $0.kind != $1.kind { return ($0.kind?.rawValue ?? "") < ($1.kind?.rawValue ?? "") }
            if $0.managerIdentifier != $1.managerIdentifier { return ($0.managerIdentifier ?? "") < ($1.managerIdentifier ?? "") }
            return $0.version < $1.version
        }
        guard document.schemaVersion == 2 || entries.allSatisfy({
            $0.kind == nil && $0.managerIdentifier == nil && $0.installationManager == nil
        }) else { throw AppsBackupError.invalid }
        guard document.schemaVersion == 1 || entries.allSatisfy({ entry in
            guard let kind = entry.kind else { return false }
            return kind == .macOSApplication || entry.managerIdentifier != nil
        }) else { throw AppsBackupError.invalid }
        return AppsBackupDocument(schemaVersion: document.schemaVersion, createdAt: document.createdAt, applications: entries)
    }

    private static func string(_ value: String) throws -> String {
        guard value.utf8.count <= maxStringBytes else { throw AppsBackupError.invalid }
        let result = value.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty, result.utf8.count <= maxStringBytes,
              !result.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw AppsBackupError.invalid
        }
        return result
    }
}

enum AppsBackupStatus: String, Sendable {
    case installed, missing, review, differentVersion
    var localizationKey: String { "apps.backup.status.\(rawValue)" }
}

struct AppsBackupComparison: Identifiable, Equatable, Sendable {
    let id: Int
    let entry: AppsBackupEntry
    let status: AppsBackupStatus
    let installedVersions: [String]
    let installedCopies: [AppsBackupInstalledCopy]
}

struct AppsBackupInstalledCopy: Sendable, Equatable {
    let version: String
    let path: String
}

enum AppsBackupMatcher {
    static func compare(
        _ document: AppsBackupDocument,
        with items: [AppsInventoryItem],
        issues: [AppsInventoryIssue] = []
    ) -> [AppsBackupComparison] {
        let apps = items.filter {
            $0.kind == .macOSApplication && !$0.bundleIdentifier.isEmpty
                && !AppsSystemApplicationPolicy.shouldExclude(path: $0.path, bundleIdentifier: $0.bundleIdentifier)
        }
        let byID = Dictionary(grouping: apps, by: { normalize($0.bundleIdentifier) })
        let backupIDs = Dictionary(grouping: document.applications.compactMap(\.bundleIdentifier), by: normalize)
        let productKeys = document.applications.compactMap { entry -> String? in
            if let kind = entry.kind, kind != .macOSApplication, let identifier = entry.managerIdentifier {
                return packageKey(kind: kind, identifier: identifier)
            }
            return entry.bundleIdentifier.map { "bundle:\(normalize($0))" }
        }
        let duplicateProductKeys = Set(Dictionary(grouping: productKeys, by: { $0 }).filter { $0.value.count > 1 }.keys)
        let names = Set(apps.map { normalize($0.displayName) })
        let packages = Dictionary(grouping: items.filter { $0.kind != .macOSApplication && $0.managerIdentifier != nil }) {
            packageKey(kind: $0.kind, identifier: $0.managerIdentifier ?? "")
        }
        let recoverableEntries = document.applications.filter {
            !AppsSystemApplicationPolicy.shouldExclude(bundleIdentifier: $0.bundleIdentifier)
        }
        return recoverableEntries.enumerated().map { index, entry in
            let isPackage = entry.kind.map { $0 != .macOSApplication } ?? false
            let matches: [AppsInventoryItem]
            if isPackage, let kind = entry.kind, let identifier = entry.managerIdentifier {
                matches = packages[packageKey(kind: kind, identifier: identifier)] ?? []
            } else {
                matches = entry.bundleIdentifier.flatMap { byID[normalize($0)] } ?? []
            }
            let backupDuplicate = entry.bundleIdentifier.map { (backupIDs[normalize($0)]?.count ?? 0) > 1 } ?? false
            let productKey: String? = isPackage
                ? entry.kind.flatMap { kind in entry.managerIdentifier.map { packageKey(kind: kind, identifier: $0) } }
                : entry.bundleIdentifier.map { "bundle:\(normalize($0))" }
            let duplicate = backupDuplicate || productKey.map { duplicateProductKeys.contains($0) } == true
            let status: AppsBackupStatus
            if duplicate || matches.count > 1 {
                status = .review
            } else if matches.isEmpty, let kind = entry.kind,
                      issues.contains(where: { $0.kind == kind && $0.meansInventoryMayBeIncomplete }) {
                status = .review
            } else if let match = matches.first {
                // Unknown inventory versions cannot prove equality.
                status = match.version == "—" || entry.version == "—" ? .review
                    : (match.version.precomposedStringWithCanonicalMapping == entry.version ? .installed : .differentVersion)
            } else if isPackage {
                status = .missing
            } else {
                status = names.contains(normalize(entry.name)) ? .review : .missing
            }
            return AppsBackupComparison(id: index, entry: entry, status: status,
                                        installedVersions: Array(Set(matches.map(\.version))).sorted(),
                                        installedCopies: matches.map { AppsBackupInstalledCopy(version: $0.version, path: $0.path) }
                                            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
        }
    }

    private static func normalize(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func packageKey(kind: AppsInventoryKind?, identifier: String) -> String {
        "\(kind?.rawValue ?? ""):\(normalize(identifier))"
    }
}

/// JSON values never become filesystem paths. Only the explicitly selected panel URL is used.
struct AppsBackupFileStore {
    let isTestMode: Bool
    let sandboxRoot: URL?

    func validate(_ url: URL) throws {
        guard url.isFileURL else { throw AppsBackupError.unsafePath }
        guard isTestMode else { return }
        guard let root = sandboxRoot?.standardizedFileURL,
              root == root.resolvingSymlinksInPath().standardizedFileURL,
              !url.pathComponents.contains(".."),
              url.standardizedFileURL.path.hasPrefix(root.path + "/"),
              url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root.path + "/") else {
            throw AppsBackupError.unsafePath
        }
        var current = url.standardizedFileURL
        while current.path != root.path {
            if (try? current.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw AppsBackupError.unsafePath
            }
            current.deleteLastPathComponent()
        }
    }

    func read(from url: URL) throws -> AppsBackupDocument {
        try validate(url)
        guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw AppsBackupError.invalid
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // A bounded read also handles files that grow after the panel closes.
        let data = try handle.read(upToCount: AppsBackupCodec.maxBytes + 1) ?? Data()
        return try AppsBackupCodec.decode(data)
    }

    func write(_ document: AppsBackupDocument, to url: URL) throws {
        let data = try AppsBackupCodec.encode(document)
        try validate(url)
        try data.write(to: url, options: .atomic)
    }
}
