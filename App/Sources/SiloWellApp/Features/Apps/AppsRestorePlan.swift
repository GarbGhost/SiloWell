import Foundation

/// A read-only recovery preview derived from an imported backup comparison.
/// Commands are data for display/copy only; this type never launches a process.
struct AppsRestorePlanRow: Identifiable, Equatable, Sendable {
    let comparison: AppsBackupComparison
    var relatedComparisons: [AppsBackupComparison] = []
    let package: AppsRestorePackage?

    var id: Int { comparison.id }
    var comparisons: [AppsBackupComparison] { [comparison] + relatedComparisons }
    var command: String? { package?.command }
    var selectableByDefault: Bool { package != nil }
    var requiresVersionReview: Bool { comparisons.contains { $0.entry.version == "—" } }
}

/// Only an explicit, validated manager identity can join multiple backup rows.
struct AppsRestorePackage: Hashable, Sendable {
    let kind: AppsInventoryKind
    let identifier: String

    var command: String {
        kind == .homebrewCask ? "brew install --cask \(identifier)" : "brew install \(identifier)"
    }
}

enum AppsRestorePlanner {
    static func rows(from comparisons: [AppsBackupComparison]) -> [AppsRestorePlanRow] {
        var result: [AppsRestorePlanRow] = []
        var indexByPackage: [AppsRestorePackage: Int] = [:]
        for comparison in comparisons {
            let package = comparison.status == .missing ? package(for: comparison.entry) : nil
            if let package, let index = indexByPackage[package] {
                result[index].relatedComparisons.append(comparison)
            } else {
                if let package { indexByPackage[package] = result.count }
                result.append(AppsRestorePlanRow(comparison: comparison, package: package))
            }
        }
        return result
    }

    static func command(for entry: AppsBackupEntry) -> String? {
        package(for: entry)?.command
    }

    private static func package(for entry: AppsBackupEntry) -> AppsRestorePackage? {
        guard let kind = entry.installationManager ?? entry.kind,
              let identifier = entry.managerIdentifier else { return nil }
        switch kind {
        case .homebrewFormula:
            guard validHomebrewToken(identifier) else { return nil }
            return AppsRestorePackage(kind: kind, identifier: identifier)
        case .homebrewCask:
            let token = identifier.hasPrefix("homebrew:cask:")
                ? String(identifier.dropFirst("homebrew:cask:".count)) : identifier
            guard validHomebrewToken(token) else { return nil }
            return AppsRestorePackage(kind: kind, identifier: token)
        case .npmGlobal:
            return nil
        case .macOSApplication:
            return nil
        }
    }

    static func brewfilePreview(for comparisons: [AppsBackupComparison], taps: [String]) -> String? {
        brewfilePreview(forPlan: rows(from: comparisons), taps: taps)
    }

    static func commands(for rows: [AppsRestorePlanRow], selectedIDs: Set<Int>) -> [String] {
        rows.filter { selectedIDs.contains($0.id) }.compactMap(\.command)
    }

    static func brewfilePreview(forPlan rows: [AppsRestorePlanRow], taps: [String]) -> String? {
        let packages = rows.compactMap(\.package)
        let formulae = packages.filter { $0.kind == .homebrewFormula }.map(\.identifier).sorted()
        let casks = packages.filter { $0.kind == .homebrewCask }.map(\.identifier).sorted()
        guard !formulae.isEmpty || !casks.isEmpty else { return nil }
        let allTokens = formulae + casks
        let requiredTaps = taps.filter { tap in
            validTap(tap) && allTokens.contains(where: { $0.hasPrefix(tap + "/") })
        }.sorted()
        return (requiredTaps.map { "tap \"\($0)\"" }
                + formulae.map { "brew \"\($0)\"" }
                + casks.map { "cask \"\($0)\"" }).joined(separator: "\n")
    }

    private static func validHomebrewToken(_ value: String) -> Bool {
        let pattern = #"^[a-z0-9][a-z0-9@._+/-]*$"#
        guard value.range(of: pattern, options: .regularExpression) != nil,
              !value.contains(".."), !value.hasSuffix("/"), !value.hasPrefix("/") else { return false }
        return value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
    }

    private static func validTap(_ value: String) -> Bool {
        value.range(of: #"^[a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*$"#, options: .regularExpression) != nil
    }

}
