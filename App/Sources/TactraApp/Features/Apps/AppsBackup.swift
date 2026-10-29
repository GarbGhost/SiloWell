import Foundation

struct AppsBackupEntry: Codable, Equatable, Sendable {
    let name: String
    let bundleIdentifier: String?
    let version: String
}

struct AppsBackupDocument: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let createdAt: Date
    let applications: [AppsBackupEntry]
}

struct AppsBackupNavigationState: Equatable {
    private(set) var comparisonDocument: AppsBackupDocument?

    var isComparing: Bool { comparisonDocument != nil }

    mutating func showComparison(_ document: AppsBackupDocument) {
        comparisonDocument = document
    }

    mutating func returnToAppsList() {
        comparisonDocument = nil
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
        try validated(AppsBackupDocument(schemaVersion: 1, createdAt: date, applications: items.map {
            AppsBackupEntry(name: $0.displayName, bundleIdentifier: $0.bundleIdentifier.isEmpty ? nil : $0.bundleIdentifier,
                            version: $0.version)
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
        guard document.schemaVersion == 1 else { throw AppsBackupError.unsupported }
        guard document.applications.count <= maxEntries else { throw AppsBackupError.tooLarge }
        let entries = try document.applications.map { entry in
            AppsBackupEntry(name: try string(entry.name),
                            bundleIdentifier: try entry.bundleIdentifier.map { try string($0) },
                            version: try string(entry.version))
        }.sorted {
            if $0.name != $1.name { return $0.name < $1.name }
            if $0.bundleIdentifier != $1.bundleIdentifier { return ($0.bundleIdentifier ?? "") < ($1.bundleIdentifier ?? "") }
            return $0.version < $1.version
        }
        return AppsBackupDocument(schemaVersion: 1, createdAt: document.createdAt, applications: entries)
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

struct AppsBackupComparison: Identifiable, Sendable {
    let id: Int
    let entry: AppsBackupEntry
    let status: AppsBackupStatus
    let installedVersions: [String]
}

enum AppsBackupMatcher {
    static func compare(_ document: AppsBackupDocument, with items: [AppsInventoryItem]) -> [AppsBackupComparison] {
        let byID = Dictionary(grouping: items.filter { !$0.bundleIdentifier.isEmpty }, by: { normalize($0.bundleIdentifier) })
        let backupIDs = Dictionary(grouping: document.applications.compactMap(\.bundleIdentifier), by: normalize)
        let names = Set(items.map { normalize($0.displayName) })
        return document.applications.enumerated().map { index, entry in
            let matches = entry.bundleIdentifier.flatMap { byID[normalize($0)] } ?? []
            let duplicate = entry.bundleIdentifier.map { (backupIDs[normalize($0)]?.count ?? 0) > 1 } ?? false
            let status: AppsBackupStatus
            if duplicate || matches.count > 1 {
                status = .review
            } else if let match = matches.first {
                // Unknown inventory versions cannot prove equality.
                status = match.version == "—" || entry.version == "—" ? .review
                    : (match.version.precomposedStringWithCanonicalMapping == entry.version ? .installed : .differentVersion)
            } else {
                status = names.contains(normalize(entry.name)) ? .review : .missing
            }
            return AppsBackupComparison(id: index, entry: entry, status: status,
                                        installedVersions: Array(Set(matches.map(\.version))).sorted())
        }
    }

    private static func normalize(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.lowercased()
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
