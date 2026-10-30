import Foundation

/// A read-only recovery preview derived from an imported backup comparison.
/// Commands are data for display/copy only; this type never launches a process.
struct AppsRestorePlanRow: Identifiable, Equatable, Sendable {
    let id: Int
    let comparison: AppsBackupComparison
    let command: String?
    let selectableByDefault: Bool
    let requiresVersionReview: Bool
}

enum AppsRestorePlanner {
    static func rows(from comparisons: [AppsBackupComparison]) -> [AppsRestorePlanRow] {
        comparisons.map { comparison in
            let command = comparison.status == .missing ? command(for: comparison.entry) : nil
            return AppsRestorePlanRow(
                id: comparison.id,
                comparison: comparison,
                command: command,
                selectableByDefault: command != nil,
                requiresVersionReview: comparison.entry.version == "—"
            )
        }
    }

    static func command(for entry: AppsBackupEntry) -> String? {
        guard let kind = entry.installationManager ?? entry.kind,
              let identifier = entry.managerIdentifier else { return nil }
        switch kind {
        case .homebrewFormula:
            guard validHomebrewToken(identifier) else { return nil }
            return "brew install \(identifier)"
        case .homebrewCask:
            let token = identifier.hasPrefix("homebrew:cask:")
                ? String(identifier.dropFirst("homebrew:cask:".count)) : identifier
            guard validHomebrewToken(token) else { return nil }
            return "brew install --cask \(token)"
        case .npmGlobal:
            return nil
        case .macOSApplication:
            return nil
        }
    }

    static func brewfilePreview(for comparisons: [AppsBackupComparison], taps: [String]) -> String? {
        let missing = comparisons.filter { $0.status == .missing }
        let formulae = missing.compactMap { row -> String? in
            guard row.entry.kind == .homebrewFormula, let token = row.entry.managerIdentifier,
                  validHomebrewToken(token) else { return nil }
            return token
        }.sorted()
        let casks = missing.compactMap { row -> String? in
            guard row.entry.kind == .homebrewCask, let raw = row.entry.managerIdentifier else { return nil }
            let token = raw.hasPrefix("homebrew:cask:") ? String(raw.dropFirst("homebrew:cask:".count)) : raw
            return validHomebrewToken(token) ? token : nil
        }.sorted()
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
