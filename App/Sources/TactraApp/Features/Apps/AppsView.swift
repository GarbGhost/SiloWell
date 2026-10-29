import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    @Environment(\.locale) private var locale
    @ObservedObject private var inventory: AppsInventoryModel
    @State private var searchText = ""
    @State private var navigation = AppsBackupNavigationState()
    @State private var backupError: String?
    @State private var backupSaved = false
    @State private var issuesExpanded = false
    private let backupStore: AppsBackupFileStore

    init(inventory: AppsInventoryModel, isTestMode: Bool, sandboxRoot: URL?) {
        backupStore = AppsBackupFileStore(isTestMode: isTestMode, sandboxRoot: sandboxRoot)
        _inventory = ObservedObject(wrappedValue: inventory)
    }

    private var backup: AppsBackupDocument? { navigation.comparisonDocument }
    private var visibleItems: [AppsInventoryItem] {
        let items = inventory.items.filter { item in
            switch navigation.section {
            case .macOS: item.kind == .macOSApplication
            case .packages: item.kind != .macOSApplication
            case .comparison: true
            }
        }
        return AppsInventorySearch.filter(items, query: searchText)
    }

    private func allItems(in kind: AppsInventoryKind) -> [AppsInventoryItem] {
        inventory.items.filter { $0.kind == kind }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(SiloWellLocalization.text("apps.sections", locale: locale), selection: Binding(
                get: { navigation.section }, set: { navigation.select($0) }
            )) {
                Text(SiloWellLocalization.text("apps.tab.macos", locale: locale)).tag(AppsBackupNavigationState.Section.macOS)
                Text(SiloWellLocalization.text("apps.tab.packages", locale: locale)).tag(AppsBackupNavigationState.Section.packages)
                if backup != nil {
                    Text(SiloWellLocalization.text("apps.backup.comparisonTab", locale: locale)).tag(AppsBackupNavigationState.Section.comparison)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel(SiloWellLocalization.text("apps.sections", locale: locale))
            .accessibilityIdentifier("apps.sections")

            HStack(spacing: 8) {
                TextField(SiloWellLocalization.text("apps.search", locale: locale), text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(SiloWellLocalization.text("apps.search", locale: locale))
                    .accessibilityIdentifier("apps.search")
                if navigation.section != .comparison {
                    Button { inventory.refresh(locale: locale) } label: { Label("apps.refresh", systemImage: "arrow.clockwise") }
                        .labelStyle(.iconOnly).help(SiloWellLocalization.text("apps.refresh", locale: locale))
                        .accessibilityLabel(SiloWellLocalization.text("apps.refresh", locale: locale)).disabled(inventory.isLoading)
                }
            }
            if navigation.section != .comparison {
                ViewThatFits(in: .horizontal) {
                    HStack { backupButtons }
                    VStack(alignment: .leading, spacing: 6) { backupButtons }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if backupSaved { Text(SiloWellLocalization.text("apps.backup.saved", locale: locale)).font(.caption).foregroundStyle(.secondary) }

            Group {
                switch navigation.section {
                case .macOS: macOSContent
                case .packages: packagesContent
                case .comparison:
                    if let backup {
                        AppsBackupResultsView(document: backup, items: inventory.items, query: searchText, issues: inventory.issues)
                    }
                }
            }
            .id(navigation.section)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(14)
        .navigationTitle(SiloWellLocalization.text("apps.title", locale: locale))
        .alert(SiloWellLocalization.text("apps.backup.error.title", locale: locale), isPresented: Binding(
            get: { backupError != nil }, set: { if !$0 { backupError = nil } }
        )) {
            Button(SiloWellLocalization.text("apps.backup.ok", locale: locale)) { backupError = nil }
        } message: { Text(SiloWellLocalization.text(backupError ?? "apps.backup.error.io", locale: locale)) }
        .onAppear { inventory.refresh(locale: locale) }
        .onChange(of: locale.identifier) { _ in inventory.refresh(locale: locale) }
        .onDisappear { inventory.cancelRefresh() }
    }

    @ViewBuilder private var backupButtons: some View {
        Button(SiloWellLocalization.text("apps.backup.export", locale: locale), action: exportBackup)
            .disabled(!inventory.hasLoaded || inventory.isLoading)
        Button(SiloWellLocalization.text("apps.backup.import", locale: locale), action: importBackup)
            .disabled(!inventory.hasLoaded || inventory.isLoading)
    }

    private var macOSContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(format: SiloWellLocalization.text("apps.count.shown", locale: locale),
                        visibleItems.count, inventory.items.filter { $0.kind == .macOSApplication }.count))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if inventory.isLoading && inventory.items.isEmpty {
                ProgressView(SiloWellLocalization.text("apps.loading", locale: locale))
            } else if let issue = inventory.issues.first, visibleItems.isEmpty {
                VStack(spacing: 8) {
                    Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Button { inventory.refresh(locale: locale) } label: { Label("apps.retry", systemImage: "arrow.clockwise") }
                        .disabled(inventory.isLoading)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleItems.isEmpty { emptyState }
            else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                            appRow(item, ordinal: index + 1)
                            Divider().padding(.leading, 42)
                        }
                    }
                }
            }
            issuesDisclosure
        }
    }

    private var packagesContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(format: SiloWellLocalization.text("apps.count.shown", locale: locale),
                        visibleItems.count, inventory.items.filter { $0.kind != .macOSApplication }.count))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach([AppsInventoryKind.homebrewFormula, .homebrewCask, .npmGlobal]) { kind in
                        let rows = visibleItems.filter { $0.kind == kind }
                        let total = allItems(in: kind).count
                        DisclosureGroup(isExpanded: Binding(
                            get: { inventory.expandedPackageGroups.contains(kind) },
                            set: { inventory.setPackageGroup(kind, expanded: $0) }
                        )) {
                            if let issue = inventory.issues.first(where: { $0.kind == kind }) {
                                Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                                appRow(item, ordinal: index + 1)
                            }
                        } label: {
                            HStack {
                                Text(SiloWellLocalization.text(kind.titleKey, locale: locale)).font(.headline)
                                Spacer()
                                if let issue = inventory.issues.first(where: { $0.kind == kind }) {
                                    Text(total == 0
                                         ? SiloWellLocalization.text("apps.source.unavailable", locale: locale)
                                         : String(format: SiloWellLocalization.text("apps.source.staleCount", locale: locale), rows.count, total))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.orange)
                                        .help(loadErrorDescription(issue))
                                } else {
                                    Text(String(format: SiloWellLocalization.text("apps.count.shown", locale: locale), rows.count, total))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("apps.packageGroup.\(kind.rawValue)")
                        Divider()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            issuesDisclosure
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: searchText.isEmpty ? "square.grid.2x2" : "magnifyingglass").font(.largeTitle).foregroundStyle(.secondary)
            Text(searchText.isEmpty ? SiloWellLocalization.text("apps.empty", locale: locale) : SiloWellLocalization.text("apps.noMatches", locale: locale))
                .font(.headline)
            Text(SiloWellLocalization.text("apps.sourcesHint", locale: locale)).font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var issuesDisclosure: some View {
        if !inventory.issues.isEmpty {
            DisclosureGroup(isExpanded: $issuesExpanded) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(inventory.issues.enumerated()), id: \.offset) { _, issue in
                        Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } label: {
                Label(String(format: SiloWellLocalization.text("apps.issues.summary", locale: locale), inventory.issues.count), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func appRow(_ item: AppsInventoryItem, ordinal: Int) -> some View {
        HStack(spacing: 10) {
            Text("\(ordinal)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(minWidth: 24, alignment: .trailing)
                .accessibilityHidden(true)
            if item.kind == .macOSApplication {
                Image(nsImage: AppsIconCache.shared.icon(at: item.path)).resizable().frame(width: 30, height: 30).accessibilityHidden(true)
            } else {
                Image(systemName: item.kind.symbol).foregroundStyle(.secondary).frame(width: 30, height: 30).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                Text(item.kind == .macOSApplication
                     ? AppsInventoryPresentation.displayPath(item.path, relativeTo: item.sourcePath)
                     : "\(SiloWellLocalization.text(item.kind.managerTitleKey, locale: locale)) · v\(item.version)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if item.kind == .macOSApplication { Text(item.version).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help("\(item.displayName) · \(item.bundleIdentifier) · \(item.path)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(String(format: SiloWellLocalization.text("apps.row.number", locale: locale), ordinal)), \(item.displayName), v\(item.version), \(item.bundleIdentifier), \(item.path)")
    }

    private func loadErrorDescription(_ issue: AppsInventoryIssue) -> String {
        let message = SiloWellLocalization.text(issue.message, locale: locale)
        if let kind = issue.kind {
            return String(format: message, locale: locale, SiloWellLocalization.text(kind.managerTitleKey, locale: locale))
        }
        guard !issue.path.isEmpty else { return message }
        return String(format: message, locale: locale, issue.path)
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "SiloWell-Apps-Backup.json"
        panel.directoryURL = backupStore.isTestMode ? backupStore.sandboxRoot : nil
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try backupStore.write(AppsBackupCodec.document(items: inventory.items), to: url); backupSaved = true }
        catch { showBackupError(error) }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = backupStore.isTestMode ? backupStore.sandboxRoot : nil
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { navigation.showComparison(try backupStore.read(from: url)); backupSaved = false }
        catch { showBackupError(error) }
    }

    private func showBackupError(_ error: Error) {
        backupSaved = false
        backupError = (error as? AppsBackupError ?? .io).localizationKey
    }
}
