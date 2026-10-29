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
            guard validNPMName(identifier) else { return nil }
            return "npm install -g \(identifier)"
        case .macOSApplication:
            return nil
        }
    }

    private static func validHomebrewToken(_ value: String) -> Bool {
        let pattern = #"^[a-z0-9][a-z0-9@._+/-]*$"#
        guard value.range(of: pattern, options: .regularExpression) != nil,
              !value.contains(".."), !value.hasSuffix("/"), !value.hasPrefix("/") else { return false }
        return value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
    }

    private static func validNPMName(_ value: String) -> Bool {
        let pattern = #"^(?:[a-z0-9][a-z0-9._-]*|@[a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*)$"#
        return value.range(of: pattern, options: .regularExpression) != nil
    }
}
