import SwiftUI
import AppKit

/// Availability is independent of any automatic-installation backend.
enum AppsRestoreHomebrewReadiness: Equatable {
    case checking, ready(version: String, path: String), missing, unknown

    static func forPlan(_ rows: [AppsRestorePlanRow], state: HomebrewWorkflowState) -> Self? {
        guard rows.contains(where: { $0.package != nil }) else { return nil }
        switch state {
        case let .installed(version, path): return .ready(version: version, path: path)
        case .missing: return .missing
        case .checking, .installing: return .checking
        case .broken, .installFailed: return .unknown
        }
    }

    var localizationKey: String {
        switch self {
        case .checking: "apps.restore.homebrew.checking"
        case .ready: "apps.restore.homebrew.ready"
        case .missing: "apps.restore.homebrew.missing"
        case .unknown: "apps.restore.homebrew.unknown"
        }
    }

    var symbol: String {
        switch self {
        case .checking: "clock"
        case .ready: "checkmark.circle"
        case .missing: "info.circle"
        case .unknown: "questionmark.circle"
        }
    }
}

struct AppsBackupResultsView: View {
    @Environment(\.locale) private var locale
    @State private var installedExpanded = false
    @State private var selectedRestoreIDs: Set<Int> = []
    let document: AppsBackupDocument
    let fileName: String
    let items: [AppsInventoryItem]
    var issues: [AppsInventoryIssue] = []
    @ObservedObject var homebrewCoordinator: HomebrewInstallationCoordinator
    let onClose: () -> Void

    var body: some View {
        let rows = AppsBackupMatcher.compare(document, with: items, issues: issues)
        let missing = rows.filter { $0.status == .missing }
        let review = rows.filter { $0.status == .review }
        let installed = rows.filter { $0.status == .installed || $0.status == .differentVersion }
        let planRows = AppsRestorePlanner.rows(from: rows)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(SiloWellLocalization.text("apps.backup.title", locale: locale))
                        .font(.title2.weight(.semibold))
                    Text(fileName).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Text(SiloWellLocalization.text("apps.backup.readOnlyHint", locale: locale))
                        .font(.caption).foregroundStyle(.secondary)
                    if document.applications.contains(where: { $0.kind == .npmGlobal }) {
                        Text(String(format: SiloWellLocalization.text("apps.backup.skippedLegacyNPM", locale: locale),
                                    document.applications.filter { $0.kind == .npmGlobal }.count))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(document.createdAt, style: .date).font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                Button(action: onClose) {
                    Label(SiloWellLocalization.text("apps.backup.closeComparison", locale: locale), systemImage: "xmark")
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("apps.backup.closeComparison")
            }
            HStack(spacing: 8) {
                comparisonCount("apps.backup.status.missing", count: missing.count, symbol: "arrow.down.circle")
                comparisonCount("apps.backup.status.review", count: review.count, symbol: "questionmark.circle")
                comparisonCount("apps.backup.status.installed", count: installed.count, symbol: "checkmark.circle")
            }
            HStack(spacing: 8) {
                Text(SiloWellLocalization.text("apps.restore.previewOnly", locale: locale))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button(SiloWellLocalization.text("apps.restore.copySelected", locale: locale)) {
                    copySelectedCommands(planRows)
                }
                .disabled(!planRows.contains { $0.command != nil && selectedRestoreIDs.contains($0.id) })
                .accessibilityIdentifier("apps.restore.copySelected")
            }
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        comparisonGroup("apps.backup.status.missing", rows: missing, contentWidth: geometry.size.width)
                        if !missing.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(SiloWellLocalization.text("apps.restore.planTitle", locale: locale)).font(.headline)
                                if let readiness = AppsRestoreHomebrewReadiness.forPlan(planRows, state: homebrewCoordinator.state) {
                                    Label(SiloWellLocalization.text(readiness.localizationKey, locale: locale), systemImage: readiness.symbol)
                                        .font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .accessibilityIdentifier("apps.restore.homebrew.readiness")
                                    if case let .ready(version, path) = readiness {
                                        Text("\(version) · \(path)").font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                }
                                if let brewfile = AppsRestorePlanner.brewfilePreview(forPlan: planRows, taps: document.taps ?? []) {
                                    DisclosureGroup(SiloWellLocalization.text("apps.restore.brewfilePreview", locale: locale)) {
                                        Text(brewfile).font(.caption.monospaced()).textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .accessibilityIdentifier("apps.restore.brewfilePreview")
                                }
                                ForEach(planRows.filter { $0.comparison.status == .missing }) { row in
                                    restorePlanRow(row)
                                }
                            }
                        }
                        comparisonGroup("apps.backup.status.review", rows: review, contentWidth: geometry.size.width)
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
                        if rows.isEmpty { Text(SiloWellLocalization.text("apps.backup.empty", locale: locale)).foregroundStyle(.secondary) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
        .background(.regularMaterial)
        .onAppear {
            resetRestoreSelection(planRows)
            if planRows.contains(where: { $0.package != nil }) { homebrewCoordinator.refresh() }
        }
        .onChange(of: fileName) { _ in resetRestoreSelection(planRows) }
    }

    private func restorePlanRow(_ row: AppsRestorePlanRow) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if row.command != nil {
                Toggle(SiloWellLocalization.text("apps.restore.select", locale: locale),
                       isOn: Binding(get: { selectedRestoreIDs.contains(row.id) }, set: { selected in
                    if selected { selectedRestoreIDs.insert(row.id) } else { selectedRestoreIDs.remove(row.id) }
                }))
                .labelsHidden()
                .accessibilityLabel(SiloWellLocalization.text("apps.restore.select", locale: locale))
            } else {
                Image(systemName: "questionmark.circle").foregroundStyle(.secondary).frame(width: 20)
                    .accessibilityLabel(SiloWellLocalization.text("apps.backup.status.review", locale: locale))
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(row.comparisons) { comparison in
                    Text(comparison.entry.name).font(.caption.weight(.medium))
                }
                if let command = row.command {
                    Text(command).font(.caption.monospaced()).textSelection(.enabled)
                    ForEach(row.comparisons) { comparison in
                        if comparison.entry.version == "—" {
                            Text(SiloWellLocalization.text("apps.restore.versionUnknown", locale: locale))
                                .font(.caption2).foregroundStyle(.orange)
                        } else {
                            Text(String(format: SiloWellLocalization.text("apps.restore.versionWarning", locale: locale), comparison.entry.version))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    restoreSources(for: row.comparison)
                }
                ForEach(row.comparisons) { comparison in
                    if let url = AppsSavedRecoveryLink.url(for: comparison) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(SiloWellLocalization.text("apps.userSource.backup", locale: locale)).font(.caption)
                            Text(url.host ?? "").font(.caption).textSelection(.enabled)
                            Text(SiloWellLocalization.text("apps.userSource.notice", locale: locale))
                                .font(.caption2).foregroundStyle(.secondary)
                            Link(SiloWellLocalization.text("apps.userSource.open", locale: locale), destination: url)
                                .font(.caption).help(url.absoluteString)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func restoreSources(for comparison: AppsBackupComparison) -> some View {
        if let record = AppsRestoreSources.builtIn.resolve(comparison) {
            Text("\(record.application) · \(record.developer)").font(.caption).foregroundStyle(.secondary)
            if record.sources.count > 1 {
                Text(SiloWellLocalization.text("apps.restore.source.alternatives", locale: locale))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(Array(record.sources.enumerated()), id: \.offset) { _, source in
                // Link performs no work until the user explicitly activates it.
                Link(SiloWellLocalization.text(source.target.localizationKey, locale: locale), destination: source.url)
                    .font(.caption).help(source.url.absoluteString)
            }
            HStack(spacing: 4) {
                Text(SiloWellLocalization.text("apps.restore.source.checkedOn", locale: locale))
                Text(record.checkedOn, style: .date)
            }.font(.caption2).foregroundStyle(.secondary)
            Text(SiloWellLocalization.text("apps.restore.source.catalogNotice", locale: locale))
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Text(SiloWellLocalization.text("apps.restore.source.unknown", locale: locale))
                .font(.caption).foregroundStyle(.secondary)
            if AppsAppStoreSearch.eligible(comparison) {
                AppsAppStoreSearchView(bundleID: comparison.entry.bundleIdentifier!, name: comparison.entry.name)
                    .id("\(comparison.entry.bundleIdentifier ?? "")|\(comparison.entry.name)")
            }
        }
    }

    private func resetRestoreSelection(_ rows: [AppsRestorePlanRow]) {
        selectedRestoreIDs = Set(rows.filter { $0.comparison.status == .missing && $0.selectableByDefault }.map(\.id))
    }

    private func copySelectedCommands(_ rows: [AppsRestorePlanRow]) {
        let commands = AppsRestorePlanner.commands(for: rows, selectedIDs: selectedRestoreIDs)
        guard !commands.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(commands.joined(separator: "\n"), forType: .string)
    }

    private func comparisonCount(_ titleKey: String, count: Int, symbol: String) -> some View {
        Label {
            Text("\(SiloWellLocalization.text(titleKey, locale: locale)): \(count)")
                .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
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

/// Transient per-row state; opening the comparison never starts a request.
private struct AppsAppStoreSearchView: View {
    @Environment(\.locale) private var locale
    let bundleID: String
    let name: String
    @State private var searching = false
    @State private var outcome: AppsAppStoreSearch.Outcome?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button(SiloWellLocalization.text(searching ? "apps.store.searching" : "apps.store.search", locale: locale)) {
                searching = true
                outcome = nil
                searchTask = Task { @MainActor in
                    let result = await AppsAppStoreSearch().search(bundleID: bundleID, name: name)
                    guard !Task.isCancelled else { return }
                    outcome = result
                    searching = false
                }
            }.disabled(searching).font(.caption)
            Text(SiloWellLocalization.text("apps.store.notice", locale: locale))
                .font(.caption2).foregroundStyle(.secondary)
            if let outcome {
                Text(SiloWellLocalization.text(outcome.localizationKey, locale: locale))
                    .font(.caption2).foregroundStyle(.secondary)
                if case let .found(url) = outcome {
                    Link(SiloWellLocalization.text("apps.restore.source.appStore", locale: locale), destination: url)
                        .font(.caption).help(url.absoluteString)
                }
            }
        }.onDisappear { searchTask?.cancel(); searching = false }
    }
}
