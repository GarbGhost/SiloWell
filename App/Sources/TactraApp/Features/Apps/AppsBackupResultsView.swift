import SwiftUI

struct AppsBackupResultsView: View {
    @Environment(\.locale) private var locale
    @State private var installedExpanded = false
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
                || ($0.entry.managerIdentifier?.localizedStandardContains(query) ?? false)
        }
        VStack(alignment: .leading, spacing: 8) {
            Text(document.createdAt, style: .date).font(.caption).foregroundStyle(.secondary)
            Text(String(format: SiloWellLocalization.text("apps.backup.summary", locale: locale),
                        rows.count, rows.filter { $0.status == .installed || $0.status == .differentVersion }.count,
                        rows.filter { $0.status == .missing }.count, rows.filter { $0.status == .review }.count))
                .font(.subheadline.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        comparisonGroup("apps.backup.status.missing", rows: filtered.filter { $0.status == .missing }, contentWidth: geometry.size.width)
                        comparisonGroup("apps.backup.status.review", rows: filtered.filter { $0.status == .review }, contentWidth: geometry.size.width)
                        let installed = filtered.filter { $0.status == .installed || $0.status == .differentVersion }
                        if !installed.isEmpty {
                            DisclosureGroup(isExpanded: $installedExpanded) {
                                LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width), alignment: .leading, spacing: 8) {
                                    ForEach(Array(installed.enumerated()), id: \.element.id) { index, row in
                                        comparisonRow(row, ordinal: index + 1)
                                    }
                                }
                            } label: {
                                Text(String(format: SiloWellLocalization.text("apps.backup.installedGroup", locale: locale), installed.count))
                                    .font(.headline)
                            }
                            .accessibilityIdentifier("apps.backup.installedGroup")
                        }
                        if filtered.isEmpty { Text(SiloWellLocalization.text("apps.backup.empty", locale: locale)).foregroundStyle(.secondary) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func comparisonGroup(_ titleKey: String, rows: [AppsBackupComparison], contentWidth: CGFloat) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(format: SiloWellLocalization.text("apps.backup.groupCount", locale: locale),
                            SiloWellLocalization.text(titleKey, locale: locale), rows.count))
                    .font(.headline)
                LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: contentWidth), alignment: .leading, spacing: 8) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        comparisonRow(row, ordinal: index + 1)
                    }
                }
            }
        }
    }

    private func comparisonRow(_ row: AppsBackupComparison, ordinal: Int) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 3) {
                Text(identifierDescription(row.entry)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Text(String(format: SiloWellLocalization.text("apps.backup.versions", locale: locale),
                            row.entry.version, row.installedVersions.isEmpty ? "—" : row.installedVersions.joined(separator: ", ")))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(Array(row.installedCopies.enumerated()), id: \.offset) { _, copy in
                    Text(String(format: SiloWellLocalization.text("apps.backup.installedCopy", locale: locale), copy.version, copy.path))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.top, 4)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 7) {
                    Text("\(ordinal)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 22, alignment: .trailing).accessibilityHidden(true)
                    Image(systemName: symbol(for: row.entry)).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                    Text(row.entry.name).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("v\(row.entry.version)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Label(SiloWellLocalization.text(row.status.localizationKey, locale: locale), systemImage: symbol(row.status))
                        .font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                }
                .padding(.leading, 47)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func symbol(_ status: AppsBackupStatus) -> String {
        switch status {
        case .installed: "checkmark.circle"
        case .missing: "arrow.down.circle"
        case .review: "questionmark.circle"
        case .differentVersion: "arrow.triangle.2.circlepath"
        }
    }

    private func symbol(for entry: AppsBackupEntry) -> String {
        switch entry.installationManager ?? entry.kind {
        case .macOSApplication: "app"
        case .homebrewFormula: "shippingbox"
        case .homebrewCask: "cup.and.saucer"
        case .npmGlobal: "shippingbox.fill"
        case nil: "square.grid.2x2"
        }
    }

    private func identifierDescription(_ entry: AppsBackupEntry) -> String {
        let manager = entry.installationManager ?? entry.kind
        if let bundleIdentifier = entry.bundleIdentifier {
            guard let manager, let managerIdentifier = entry.managerIdentifier else { return bundleIdentifier }
            let source = SiloWellLocalization.text(manager.managerTitleKey, locale: locale)
            return "\(bundleIdentifier) · \(String(format: SiloWellLocalization.text("apps.backup.installationSource", locale: locale), source)) (\(managerIdentifier))"
        }
        if let manager, let managerIdentifier = entry.managerIdentifier {
            return String(format: SiloWellLocalization.text("apps.backup.packageIdentifier", locale: locale),
                          SiloWellLocalization.text(manager.managerTitleKey, locale: locale), managerIdentifier)
        }
        return SiloWellLocalization.text("apps.backup.noID", locale: locale)
    }
}
