import SwiftUI

struct AppsBackupResultsView: View {
    @Environment(\.locale) private var locale
    let document: AppsBackupDocument
    let items: [AppsInventoryItem]
    let query: String
    var issues: [AppsInventoryIssue] = []

    var body: some View {
        let rows = AppsBackupMatcher.compare(document, with: items, issues: issues)
        let filtered = rows.filter {
            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || $0.entry.name.localizedStandardContains(query)
                || ($0.entry.bundleIdentifier?.localizedStandardContains(query) ?? false)
        }
        VStack(alignment: .leading, spacing: 10) {
            Text(document.createdAt, style: .date)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(String(format: SiloWellLocalization.text("apps.backup.summary", locale: locale),
                        rows.count, rows.filter { $0.status == .installed || $0.status == .differentVersion }.count,
                        rows.filter { $0.status == .missing }.count, rows.filter { $0.status == .review }.count))
                .font(.subheadline.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
            if filtered.isEmpty {
                Text(SiloWellLocalization.text("apps.backup.empty", locale: locale)).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(filtered) { row in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(row.entry.name).font(.body.weight(.medium))
                                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                Label(SiloWellLocalization.text(row.status.localizationKey, locale: locale),
                                      systemImage: symbol(row.status))
                                    .font(.subheadline)
                                Text(identifierDescription(row.entry))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                                Text(String(format: SiloWellLocalization.text("apps.backup.versions", locale: locale),
                                            row.entry.version, row.installedVersions.isEmpty ? "—" : row.installedVersions.joined(separator: ", ")))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 9)
                            .accessibilityElement(children: .combine)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func symbol(_ status: AppsBackupStatus) -> String {
        switch status {
        case .installed: return "checkmark.circle"
        case .missing: return "arrow.down.circle"
        case .review: return "questionmark.circle"
        case .differentVersion: return "arrow.triangle.2.circlepath"
        }
    }

    private func identifierDescription(_ entry: AppsBackupEntry) -> String {
        let manager = entry.installationManager ?? entry.kind
        if let bundleIdentifier = entry.bundleIdentifier {
            guard let manager, let managerIdentifier = entry.managerIdentifier else { return bundleIdentifier }
            let source = SiloWellLocalization.text(manager.managerTitleKey, locale: locale)
            let sourceLabel = String(format: SiloWellLocalization.text("apps.backup.installationSource", locale: locale), source)
            return "\(bundleIdentifier) · \(sourceLabel) (\(managerIdentifier))"
        }
        if let manager, let managerIdentifier = entry.managerIdentifier {
            let source = SiloWellLocalization.text(manager.managerTitleKey, locale: locale)
            return String(format: SiloWellLocalization.text("apps.backup.packageIdentifier", locale: locale),
                          source, managerIdentifier)
        }
        return SiloWellLocalization.text("apps.backup.noID", locale: locale)
    }
}
