import Foundation

/// Per-record recovery link edits with optional local JSON persistence
/// (`~/Library/Application Support/SiloWell/recovery-links.json`).
struct AppsRecoveryLinkSession {
    private struct Identity: Hashable {
        let path: String
        let bundleID: String
        let version: String
        let source: String
        init(_ item: AppsInventoryItem) {
            path = item.path; bundleID = item.bundleIdentifier
            version = item.version; source = item.sourcePath
        }
    }
    private enum Edit { case value(String), removed }
    private var edits: [Identity: Edit] = [:]
    private var persistedByBundleID: [String: String] = [:]
    private let persistenceURL: URL?

    init(persistenceURL: URL? = nil) {
        self.persistenceURL = persistenceURL
        if let url = persistenceURL,
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            persistedByBundleID = decoded.compactMapValues { AppsUserProvidedSourceURL.validated($0) }
        }
    }

    static func persistentDefault() -> AppsRecoveryLinkSession {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SiloWell", isDirectory: true)
            .appendingPathComponent("recovery-links.json")
        return AppsRecoveryLinkSession(persistenceURL: url)
    }

    static func errorKey(for text: String) -> String? {
        if AppsUserProvidedSourceURL.validated(text) != nil { return nil }
        if text.utf8.count > AppsUserProvidedSourceURL.maximumBytes { return "apps.userSource.error.length" }
        if URLComponents(string: text)?.scheme != "https" { return "apps.userSource.error.https" }
        return "apps.userSource.error.address"
    }

    func value(for item: AppsInventoryItem) -> String? {
        switch edits[Identity(item)] {
        case let .value(value): return value
        case .removed: return nil
        case nil:
            if persistenceURL != nil,
               !item.bundleIdentifier.isEmpty,
               let saved = persistedByBundleID[item.bundleIdentifier],
               let valid = AppsUserProvidedSourceURL.validated(saved) {
                return valid
            }
            return AppsUserProvidedSourceURL.validated(item.userProvidedSourceURL)
        }
    }

    func hasKnownRecoverySource(for item: AppsInventoryItem) -> Bool {
        if value(for: item) != nil { return true }
        if item.installationManager == .homebrewCask { return true }
        if item.detectedCaskToken != nil { return true }
        if item.detectedSourceKind != nil { return true }
        if !item.bundleIdentifier.isEmpty {
            let fakeEntry = AppsBackupEntry(name: item.displayName, bundleIdentifier: item.bundleIdentifier, version: item.version, kind: .macOSApplication)
            let fakeComparison = AppsBackupComparison(id: 0, entry: fakeEntry, status: .missing, installedVersions: [], installedCopies: [])
            if AppsRestoreSources.builtIn.resolve(fakeComparison) != nil { return true }
        }
        return false
    }

    mutating func save(_ text: String?, for item: AppsInventoryItem, in items: [AppsInventoryItem]) -> String? {
        guard item.kind == .macOSApplication,
              items.filter({ Identity($0) == Identity(item) }).count == 1 else { return "apps.userSource.error.changed" }
        if let text {
            if let error = Self.errorKey(for: text) { return error }
            edits[Identity(item)] = .value(text)
            if persistenceURL != nil, !item.bundleIdentifier.isEmpty {
                persistedByBundleID[item.bundleIdentifier] = text
                persistToDisk()
            }
        } else {
            edits[Identity(item)] = .removed
            if persistenceURL != nil, !item.bundleIdentifier.isEmpty {
                persistedByBundleID.removeValue(forKey: item.bundleIdentifier)
                persistToDisk()
            }
        }
        return nil
    }

    private func persistToDisk() {
        guard let url = persistenceURL else { return }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(persistedByBundleID) else { return }
        try? data.write(to: url, options: .atomic)
    }

    mutating func reconcile(with items: [AppsInventoryItem]) {
        let identities = Set(items.map(Identity.init))
        edits = edits.filter { identities.contains($0.key) }
    }

    func exportItems(_ items: [AppsInventoryItem]) -> [AppsInventoryItem] {
        let counts = Dictionary(grouping: items, by: Identity.init).mapValues(\.count)
        return items.map { item in
            var result = item
            if item.kind == .macOSApplication, counts[Identity(item)] == 1 {
                result.userProvidedSourceURL = value(for: item)
            }
            return result
        }
    }
}

enum AppsSavedRecoveryLink {
    static func url(for comparison: AppsBackupComparison) -> URL? {
        guard comparison.status == .missing,
              comparison.entry.kind == nil || comparison.entry.kind == .macOSApplication,
              let text = AppsUserProvidedSourceURL.validated(comparison.entry.userProvidedSourceURL) else { return nil }
        return URL(string: text)
    }
}

/// Display state reads the same per-record value used when reopening the editor.
struct AppsRecoveryLinkPresentation: Equatable {
    let value: String?
    var actionKey: String { value == nil ? "apps.userSource.edit" : "apps.userSource.change" }
    var statusKey: String? { value == nil ? nil : "apps.userSource.saved" }
}

extension AppsRecoveryLinkSession {
    func presentation(for item: AppsInventoryItem) -> AppsRecoveryLinkPresentation {
        AppsRecoveryLinkPresentation(value: value(for: item))
    }
}
