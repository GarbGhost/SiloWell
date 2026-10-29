import SwiftUI

struct AppsBackupResultsView: View {
    @Environment(\.locale) private var locale
    let document: AppsBackupDocument
    let items: [AppsInventoryItem]
    let query: String
    let onReturnToApps: () -> Void

    var body: some View {
        let rows = AppsBackupMatcher.compare(document, with: items)
        let filtered = rows.filter {
            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || $0.entry.name.localizedStandardContains(query)
                || ($0.entry.bundleIdentifier?.localizedStandardContains(query) ?? false)
        }
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onReturnToApps) {
                Label(SiloWellLocalization.text("apps.backup.back", locale: locale), systemImage: "chevron.left")
            }
            .buttonStyle(.bordered)
            .accessibilityHint(SiloWellLocalization.text("apps.backup.back.hint", locale: locale))
            .accessibilityIdentifier("apps.backup.return")
            .frame(maxWidth: .infinity, alignment: .leading)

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
                                Text(row.entry.bundleIdentifier ?? SiloWellLocalization.text("apps.backup.noID", locale: locale))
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
}
