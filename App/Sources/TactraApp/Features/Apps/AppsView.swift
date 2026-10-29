import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    @Environment(\.locale) private var locale
    @ObservedObject private var inventory: AppsInventoryModel
    @State private var searchText = ""
    @State private var backupNavigation = AppsBackupNavigationState()
    @State private var backupError: String?
    @State private var backupSaved = false
    @State private var issuesExpanded = false
    private let backupStore: AppsBackupFileStore

    init(inventory: AppsInventoryModel, isTestMode: Bool, sandboxRoot: URL?) {
        backupStore = AppsBackupFileStore(isTestMode: isTestMode, sandboxRoot: sandboxRoot)
        _inventory = ObservedObject(wrappedValue: inventory)
    }

    private var filteredItems: [AppsInventoryItem] {
        AppsInventorySearch.filter(inventory.items, query: searchText)
    }

    private var backup: AppsBackupDocument? { backupNavigation.comparisonDocument }

    var body: some View {
        Group {
            if let backup {
                comparisonView(backup)
            } else {
                appsListView
            }
        }
        .padding(18)
        .navigationTitle(SiloWellLocalization.text(backup == nil ? "apps.title" : "apps.backup.title", locale: locale))
        .alert(SiloWellLocalization.text("apps.backup.error.title", locale: locale),
               isPresented: Binding(get: { backupError != nil }, set: { if !$0 { backupError = nil } })) {
            Button(SiloWellLocalization.text("apps.backup.ok", locale: locale)) { backupError = nil }
        } message: {
            Text(SiloWellLocalization.text(backupError ?? "apps.backup.error.io", locale: locale))
        }
        .onAppear { inventory.refresh(locale: locale) }
        .onChange(of: locale.identifier) { _ in inventory.refresh(locale: locale) }
        .onDisappear { inventory.cancelRefresh() }
    }

    private var comparisonReturnButton: some View {
        Button(action: returnToAppsList) {
            Label(SiloWellLocalization.text("apps.backup.back", locale: locale), systemImage: "chevron.left")
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityLabel(SiloWellLocalization.text("apps.backup.back", locale: locale))
        .accessibilityHint(SiloWellLocalization.text("apps.backup.back.hint", locale: locale))
        .accessibilityIdentifier("apps.backup.return")
    }

    private func comparisonView(_ document: AppsBackupDocument) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 10) {
                comparisonReturnButton
                TextField(SiloWellLocalization.text("apps.search", locale: locale), text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(SiloWellLocalization.text("apps.search", locale: locale))
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("apps.backup.pinnedHeader")
            AppsBackupResultsView(document: document, items: inventory.items, query: searchText, issues: inventory.issues)
        }
        .padding(.top, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var appsListView: some View {
        VStack(spacing: 10) {
            header
            backupActions
            Text(SiloWellLocalization.text("apps.backup.hint", locale: locale))
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if backupSaved {
                Text(SiloWellLocalization.text("apps.backup.saved", locale: locale))
                    .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
            }

            TextField(SiloWellLocalization.text("apps.search", locale: locale), text: $searchText)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(SiloWellLocalization.text("apps.search", locale: locale))

            if let loadError = inventory.loadError, !inventory.items.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Label(loadErrorDescription(loadError), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        inventory.refresh(locale: locale)
                    } label: {
                        Label("apps.retry", systemImage: "arrow.clockwise")
                    }
                    .labelStyle(.iconOnly)
                    .help(SiloWellLocalization.text("apps.retry", locale: locale))
                    .accessibilityLabel(SiloWellLocalization.text("apps.retry", locale: locale))
                    .disabled(inventory.isLoading)
                }
            }

            if inventory.isLoading && inventory.items.isEmpty {
                Spacer()
                ProgressView(SiloWellLocalization.text("apps.loading", locale: locale))
                Spacer()
            } else if let loadError = inventory.loadError, filteredItems.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(SiloWellLocalization.text("apps.loadError.title", locale: locale))
                        .font(.headline)
                    Text(loadErrorDescription(loadError))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                    Button {
                        inventory.refresh(locale: locale)
                    } label: {
                        Label("apps.retry", systemImage: "arrow.clockwise")
                    }
                    .disabled(inventory.isLoading)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            } else if filteredItems.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: searchText.isEmpty ? "square.grid.2x2" : "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(searchText.isEmpty ? SiloWellLocalization.text("apps.empty", locale: locale)
                         : SiloWellLocalization.text("apps.noMatches", locale: locale))
                        .font(.headline)
                    Text(SiloWellLocalization.text("apps.sourcesHint", locale: locale))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10, pinnedViews: [.sectionHeaders]) {
                        ForEach(AppsInventoryKind.allCases) { kind in
                            let sectionItems = filteredItems.filter { $0.kind == kind }
                            Section {
                                ForEach(sectionItems) { item in
                                    appRow(item)
                                    if item.id != sectionItems.last?.id { Divider().padding(.leading, 58) }
                                }
                            } header: {
                                HStack {
                                    Text(SiloWellLocalization.text(kind.titleKey, locale: locale))
                                        .font(.headline)
                                    Spacer()
                                    Text(String(format: SiloWellLocalization.text("apps.section.count", locale: locale), sectionItems.count))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 5)
                                .background(.regularMaterial)
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }

            if !inventory.issues.isEmpty {
                DisclosureGroup(isExpanded: $issuesExpanded) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(inventory.issues.enumerated()), id: \.offset) { _, issue in
                            Label(String(format: SiloWellLocalization.text(issue.message, locale: locale), issue.path), systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Label(String(format: SiloWellLocalization.text("apps.issues.summary", locale: locale), inventory.issues.count), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if backup == nil {
                Text(String(format: SiloWellLocalization.text("apps.count", locale: locale), inventory.items.count))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                if inventory.isLoading && inventory.hasLoaded {
                    ProgressView().controlSize(.small)
                }
            }
            Spacer(minLength: 0)
            if backup == nil {
                Button { inventory.refresh(locale: locale) } label: {
                    Label("apps.refresh", systemImage: "arrow.clockwise")
                }
                .labelStyle(.iconOnly)
                .help(SiloWellLocalization.text("apps.refresh", locale: locale))
                .accessibilityLabel(SiloWellLocalization.text("apps.refresh", locale: locale))
                .disabled(inventory.isLoading)
            }
        }
    }

    @ViewBuilder private var backupActions: some View {
        if backup == nil {
            ViewThatFits(in: .horizontal) {
                HStack { backupButtons }
                VStack(alignment: .leading, spacing: 8) { backupButtons }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var backupButtons: some View {
        Button(SiloWellLocalization.text("apps.backup.export", locale: locale), action: exportBackup)
            .disabled(!inventory.hasLoaded || inventory.isLoading)
        Button(SiloWellLocalization.text("apps.backup.import", locale: locale), action: importBackup)
            .disabled(!inventory.hasLoaded || inventory.isLoading)
    }

    private func returnToAppsList() {
        backupNavigation.returnToAppsList()
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "SiloWell-Apps-Backup.json"
        panel.directoryURL = backupStore.isTestMode ? backupStore.sandboxRoot : nil
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try backupStore.write(AppsBackupCodec.document(items: inventory.items), to: url)
            backupSaved = true
        } catch { showBackupError(error) }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = backupStore.isTestMode ? backupStore.sandboxRoot : nil
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let loaded = try backupStore.read(from: url)
            backupNavigation.showComparison(loaded)
            searchText = ""
            backupSaved = false
        } catch { showBackupError(error) }
    }

    private func showBackupError(_ error: Error) {
        backupSaved = false
        backupError = (error as? AppsBackupError ?? .io).localizationKey
    }

    private func loadErrorDescription(_ issue: AppsInventoryIssue) -> String {
        let message = SiloWellLocalization.text(issue.message, locale: locale)
        if let kind = issue.kind {
            return String(format: message, locale: locale,
                          SiloWellLocalization.text(kind.managerTitleKey, locale: locale))
        }
        guard !issue.path.isEmpty else { return message }
        return String(format: message, locale: locale, issue.path)
    }

    private func appRow(_ item: AppsInventoryItem) -> some View {
        HStack(spacing: 12) {
            if item.kind == .macOSApplication {
                Image(nsImage: AppsIconCache.shared.icon(at: item.path))
                    .resizable()
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: item.kind.symbol)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayName)
                    .font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                Text(String(format: SiloWellLocalization.text("apps.version", locale: locale), item.version))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(item.kind == .macOSApplication
                     ? AppsInventoryPresentation.displayPath(item.path, relativeTo: item.sourcePath)
                     : SiloWellLocalization.text(item.kind.managerTitleKey, locale: locale))
                    .accessibilityLabel(item.kind == .macOSApplication ? item.path : SiloWellLocalization.text(item.kind.managerTitleKey, locale: locale))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.kind == .macOSApplication ? item.path : SiloWellLocalization.text(item.kind.managerTitleKey, locale: locale))
                if let manager = item.installationManager {
                    Text(String(format: SiloWellLocalization.text("apps.installedBy", locale: locale),
                                SiloWellLocalization.text(manager.managerTitleKey, locale: locale)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
