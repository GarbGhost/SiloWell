import Foundation

enum AppsRestoreSourceTarget: Equatable, Sendable {
    case website(host: String)
    case macAppStore(id: String)
    case githubReleases(owner: String, repository: String)
    case homebrew(kind: AppsInventoryKind, token: String)

    var localizationKey: String {
        switch self {
        case .website: "apps.restore.source.website"
        case .macAppStore: "apps.restore.source.appStore"
        case .githubReleases: "apps.restore.source.github"
        case .homebrew: "apps.restore.source.homebrew"
        }
    }
}

struct AppsRestoreSource: Equatable, Sendable {
    let target: AppsRestoreSourceTarget
    let url: URL
    let evidence: String
    let evidenceURLs: [URL]
}

struct AppsRestoreSourceRecord: Equatable, Sendable {
    let bundleIdentifier: String
    let application: String
    let developer: String
    let checkedOn: Date
    let sources: [AppsRestoreSource]
}

/// Pure, offline lookup. Catalog review proves a source mapping, never the
/// authenticity of a bundle or the current availability of a URL/installer.
struct AppsRestoreSources: Sendable {
    enum CatalogError: Error { case invalid }
    private let records: [String: AppsRestoreSourceRecord]

    init(catalog: [AppsRestoreSourceRecord]) throws {
        var records: [String: AppsRestoreSourceRecord] = [:]
        var identities = Set<String>()
        for record in catalog {
            guard Self.matches(record.bundleIdentifier, #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$"#),
                  identities.insert(record.bundleIdentifier.lowercased()).inserted,
                  Self.text(record.application), Self.text(record.developer),
                  record.checkedOn.timeIntervalSince1970.isFinite,
                  record.checkedOn.timeIntervalSince1970 >= 0,
                  !record.sources.isEmpty,
                  Set(record.sources.map(\.url)).count == record.sources.count,
                  Set(record.sources.map { $0.target.localizationKey }).count == record.sources.count,
                  record.sources.allSatisfy(Self.valid) else { throw CatalogError.invalid }
            records[record.bundleIdentifier] = record
        }
        self.records = records
    }

    private init(validated records: [String: AppsRestoreSourceRecord]) { self.records = records }

    func resolve(_ comparison: AppsBackupComparison) -> AppsRestoreSourceRecord? {
        let entry = comparison.entry
        guard comparison.status == .missing,
              entry.kind == nil || entry.kind == .macOSApplication,
              entry.installationManager == nil || entry.installationManager == .macOSApplication,
              let id = entry.bundleIdentifier else { return nil }
        // No case folding, prefix matching, name matching or domain guessing.
        return records[id]
    }

    private static func text(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        guard let range = value.range(of: pattern, options: .regularExpression) else { return false }
        return range.lowerBound == value.startIndex && range.upperBound == value.endIndex
    }

    private static func https(_ url: URL) -> URLComponents? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == "https", let host = c.host,
              matches(host, #"^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$"#),
              c.user == nil, c.password == nil, c.port == nil,
              c.query == nil, c.fragment == nil,
              !url.absoluteString.contains("%"),
              !c.percentEncodedPath.contains("%"), !c.path.contains("\\"),
              !c.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        return c
    }

    private static func valid(_ source: AppsRestoreSource) -> Bool {
        guard let c = https(source.url), text(source.evidence), !source.evidenceURLs.isEmpty,
              source.evidenceURLs.allSatisfy({ https($0) != nil }) else { return false }
        switch source.target {
        case let .website(host):
            return c.host == host && !["github.com", "apps.apple.com", "formulae.brew.sh"].contains(host)
        case let .macAppStore(id):
            return matches(id, #"^[1-9][0-9]*$"#) && c.host == "apps.apple.com" && c.path == "/app/id\(id)"
        case let .githubReleases(owner, repository):
            return matches(owner, #"^[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*$"#)
                && matches(repository, #"^[A-Za-z0-9_-][A-Za-z0-9_.-]*$"#)
                && repository != "." && repository != ".."
                && c.host == "github.com" && c.path == "/\(owner)/\(repository)/releases"
        case let .homebrew(kind, token):
            let path: String
            switch kind {
            case .homebrewCask: path = "/cask/\(token)"
            case .homebrewFormula: path = "/formula/\(token)"
            default: return false
            }
            return matches(token, #"^[a-z0-9][a-z0-9@._+-]*$"#) && !token.contains("..")
                && c.host == "formulae.brew.sh" && c.path == path
        }
    }

    // Reviewed 2026-11-05. Evidence is maintained by catalog authors, never
    // supplied by an imported ZIP. Adding an entry requires primary-source review.
    static let catalog: [AppsRestoreSourceRecord] = {
        let reviewed = Date(timeIntervalSince1970: 1_793_836_800) // 2026-11-05 00:00 UTC
        let obsEvidence = [
            URL(string: "https://obsproject.com/download")!,
            URL(string: "https://github.com/obsproject/obs-studio/blob/master/cmake/macos/helpers.cmake")!
        ]
        let iinaEvidence = [
            URL(string: "https://iina.io/")!,
            URL(string: "https://github.com/iina/iina/blob/develop/Configs/iina.xcconfig")!,
            URL(string: "https://github.com/iina/iina/blob/develop/iina.xcodeproj/project.pbxproj")!,
            URL(string: "https://github.com/iina/iina/blob/develop/README.md")!
        ]
        return [
            AppsRestoreSourceRecord(bundleIdentifier: "com.obsproject.obs-studio", application: "OBS Studio", developer: "OBS Project",
                checkedOn: reviewed, sources: [
                    AppsRestoreSource(target: .website(host: "obsproject.com"), url: URL(string: "https://obsproject.com/download")!,
                        evidence: "Official download page links the repository; macOS target explicitly sets this bundle identifier.", evidenceURLs: obsEvidence),
                    AppsRestoreSource(target: .githubReleases(owner: "obsproject", repository: "obs-studio"), url: URL(string: "https://github.com/obsproject/obs-studio/releases")!,
                        evidence: "Official macOS download page links Previous Releases in this repository.", evidenceURLs: obsEvidence)
                ]),
            AppsRestoreSourceRecord(bundleIdentifier: "com.colliderli.iina", application: "IINA", developer: "IINA contributors",
                checkedOn: reviewed, sources: [
                    AppsRestoreSource(target: .website(host: "iina.io"), url: URL(string: "https://iina.io/")!,
                        evidence: "Official site links iina/iina; iina.xcconfig sets com.colliderli.$(TARGET_NAME), and the application target is iina.", evidenceURLs: iinaEvidence),
                    AppsRestoreSource(target: .githubReleases(owner: "iina", repository: "iina"), url: URL(string: "https://github.com/iina/iina/releases")!,
                        evidence: "Official site links iina/iina; its README identifies Releases as a distribution source.", evidenceURLs: iinaEvidence)
                ])
        ]
    }()

    // A damaged catalog fails closed without breaking import or the Homebrew plan.
    static let builtIn = (try? Self(catalog: catalog)) ?? Self(validated: [:])
}
