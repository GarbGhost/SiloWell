import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    @Environment(\.locale) private var locale
    @ObservedObject private var inventory: AppsInventoryModel
    @State private var searchText = ""
    @State private var navigation = AppsBackupNavigationState()
    @State private var comparisonState = AppsBackupComparisonState(imported: nil)
    @State private var backupError: String?
    @State private var backupSaved = false
    @State private var issuesPresented = false
    private let backupStore: AppsBackupFileStore

    init(inventory: AppsInventoryModel, isTestMode: Bool, sandboxRoot: URL?) {
        backupStore = AppsBackupFileStore(isTestMode: isTestMode, sandboxRoot: sandboxRoot)
        _inventory = ObservedObject(wrappedValue: inventory)
    }

    private var visibleItems: [AppsInventoryItem] {
        let items = inventory.items.filter { item in
            switch navigation.section {
            case .macOS: item.kind == .macOSApplication
            case .packages: item.kind != .macOSApplication
            }
        }
        return AppsInventorySearch.filter(items, query: searchText)
    }

    private func allItems(in kind: AppsInventoryKind) -> [AppsInventoryItem] {
        inventory.items.filter { $0.kind == kind }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            fixedControls
            if !inventory.issues.isEmpty { issuesIndicator }
            ZStack {
                macOSContent
                    .opacity(navigation.section == .macOS ? 1 : 0)
                    .allowsHitTesting(navigation.section == .macOS)
                    .accessibilityHidden(navigation.section != .macOS)
                packagesContent
                    .opacity(navigation.section == .packages ? 1 : 0)
                    .allowsHitTesting(navigation.section == .packages)
                    .accessibilityHidden(navigation.section != .packages)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
        .padding(14)
        .navigationTitle(SiloWellLocalization.text("apps.title", locale: locale))
        .sheet(item: $comparisonState.imported) { imported in
            AppsBackupResultsView(
                document: imported.document,
                fileName: imported.fileName,
                items: inventory.items,
                issues: inventory.issues,
                onClose: { comparisonState.close() }
            )
            .frame(minWidth: 660, minHeight: 500)
        }
        .alert(SiloWellLocalization.text("apps.backup.error.title", locale: locale), isPresented: Binding(
            get: { backupError != nil }, set: { if !$0 { backupError = nil } }
        )) {
            Button(SiloWellLocalization.text("apps.backup.ok", locale: locale)) { backupError = nil }
        } message: { Text(SiloWellLocalization.text(backupError ?? "apps.backup.error.io", locale: locale)) }
        .onAppear { inventory.refresh(locale: locale) }
        .onChange(of: locale.identifier) { _ in inventory.refresh(locale: locale) }
        .onDisappear { inventory.cancelRefresh() }
    }

    private var fixedControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(SiloWellLocalization.text("apps.sections", locale: locale), selection: Binding(
                get: { navigation.section }, set: { navigation.select($0) }
            )) {
                Text(SiloWellLocalization.text("apps.tab.macos", locale: locale)).tag(AppsBackupNavigationState.Section.macOS)
                Text(SiloWellLocalization.text("apps.tab.packages", locale: locale)).tag(AppsBackupNavigationState.Section.packages)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel(SiloWellLocalization.text("apps.sections", locale: locale))
            .accessibilityIdentifier("apps.sections")

            HStack(spacing: 8) {
                TextField(SiloWellLocalization.text("apps.search", locale: locale), text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(SiloWellLocalization.text("apps.search", locale: locale))
                    .accessibilityIdentifier("apps.search")
                Button { inventory.refresh(locale: locale) } label: { Label("apps.refresh", systemImage: "arrow.clockwise") }
                    .labelStyle(.iconOnly).help(SiloWellLocalization.text("apps.refresh", locale: locale))
                    .accessibilityLabel(SiloWellLocalization.text("apps.refresh", locale: locale)).disabled(inventory.isLoading)
            }
            ViewThatFits(in: .horizontal) {
                HStack { backupButtons }
                VStack(alignment: .leading, spacing: 6) { backupButtons }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if backupSaved {
                Text(SiloWellLocalization.text("apps.backup.saved", locale: locale))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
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
            } else if visibleItems.isEmpty { emptyState }
            else {
                GeometryReader { geometry in
                    ScrollView {
                        LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width),
                                  alignment: .leading, spacing: 12) {
                            ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                                appRow(item, ordinal: index + 1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var packagesContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach([AppsInventoryKind.homebrewFormula, .homebrewCask, .npmGlobal]) { kind in
                            let rows = visibleItems.filter { $0.kind == kind }
                            let total = allItems(in: kind).count
                            let caskCounts = AppsCaskInventoryCounts.count(inventory.items)
                            DisclosureGroup(isExpanded: Binding(
                                get: { inventory.expandedPackageGroups.contains(kind) },
                                set: { inventory.setPackageGroup(kind, expanded: $0) }
                            )) {
                                VStack(alignment: .leading, spacing: 8) {
                                    if let issue = inventory.issues.first(where: { $0.kind == kind }) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                                                .font(.caption).foregroundStyle(.orange)
                                            if let context = loadErrorContext(issue) {
                                                Text(context).font(.caption).foregroundStyle(.secondary)
                                            }
                                            if issue.kind == .npmGlobal {
                                                Button { inventory.retryNPM(locale: locale) } label: {
                                                    Label(SiloWellLocalization.text("apps.retryNPM", locale: locale), systemImage: "arrow.clockwise")
                                                }
                                                .font(.caption)
                                                .disabled(inventory.isLoading)
                                            }
                                        }
                                        .fixedSize(horizontal: false, vertical: true)
                                    }
                                    LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width),
                                              alignment: .leading, spacing: 8) {
                                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                                            appRow(item, ordinal: index + 1)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            } label: {
                                HStack {
                                    Text(SiloWellLocalization.text(kind.titleKey, locale: locale)).font(.headline)
                                    Spacer()
                                    if let issue = inventory.issues.first(where: { $0.kind == kind }) {
                                        Text(total == 0
                                             ? SiloWellLocalization.text("apps.source.unavailable", locale: locale)
                                             : String(format: SiloWellLocalization.text(issue.meansInventoryMayBeIncomplete ? "apps.source.staleCount" : "apps.source.warningCount", locale: locale), rows.count, total))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.orange)
                                            .help(loadErrorDescription(issue))
                                    } else if kind == .homebrewCask {
                                        Text(String(format: SiloWellLocalization.text("apps.source.caskCount", locale: locale), caskCounts.installed, caskCounts.linkedToApplications, caskCounts.listedSeparately))
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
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
            }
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

    private var issuesIndicator: some View {
        Button { issuesPresented = true } label: {
            Label(String(format: SiloWellLocalization.text("apps.issues.summary", locale: locale), inventory.issues.count),
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: SiloWellLocalization.text("apps.issues.summary", locale: locale), inventory.issues.count))
        .accessibilityHint(SiloWellLocalization.text("apps.issues.openDetails", locale: locale))
        .accessibilityIdentifier("apps.issues.openDetails")
        .popover(isPresented: $issuesPresented, arrowEdge: .top) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(inventory.issues.enumerated()), id: \.offset) { _, issue in
                        VStack(alignment: .leading, spacing: 5) {
                            Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                                .fixedSize(horizontal: false, vertical: true)
                            if let context = loadErrorContext(issue) {
                                Text(context).font(.caption).foregroundStyle(.secondary)
                            }
                            if issue.kind == .npmGlobal {
                                Button { inventory.retryNPM(locale: locale) } label: {
                                    Label(SiloWellLocalization.text("apps.retryNPM", locale: locale), systemImage: "arrow.clockwise")
                                }
                                .disabled(inventory.isLoading)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(minWidth: 280, idealWidth: 340, maxWidth: 440, minHeight: 80, maxHeight: 340)
        }
    }

    private func appRow(_ item: AppsInventoryItem, ordinal: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(ordinal)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 24, alignment: .trailing)
                .accessibilityHidden(true)
            if item.kind == .macOSApplication {
                Image(nsImage: AppsIconCache.shared.icon(at: item.path)).resizable().frame(width: 30, height: 30).accessibilityHidden(true)
            } else {
                Image(systemName: item.kind.symbol).foregroundStyle(.secondary).frame(width: 30, height: 30).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("v\(item.version)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                Text(sourceDescription(item))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help("\(item.displayName) · \(item.bundleIdentifier) · \(item.path)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(String(format: SiloWellLocalization.text("apps.row.number", locale: locale), ordinal)), \(item.displayName), v\(item.version), \(item.bundleIdentifier), \(item.path)")
    }

    private func sourceDescription(_ item: AppsInventoryItem) -> String {
        let base = item.kind == .macOSApplication
            ? AppsInventoryPresentation.displayPath(item.path, relativeTo: item.sourcePath)
            : SiloWellLocalization.text(item.kind.managerTitleKey, locale: locale)
        guard item.installationManager == .homebrewCask || item.kind == .homebrewCask,
              let verification = item.caskReceiptVerification else { return base }
        let key: String
        switch verification {
        case .verified: key = "apps.cask.receipt.verified"
        case .unverified: key = "apps.cask.receipt.unverified"
        case .stale: key = "apps.cask.receipt.stale"
        }
        return "\(base) · \(SiloWellLocalization.text(key, locale: locale))"
    }

    private func loadErrorDescription(_ issue: AppsInventoryIssue) -> String {
        let message = SiloWellLocalization.text(issue.message, locale: locale)
        if let kind = issue.kind {
            if issue.message == "apps.error.npmVersionUnknown" { return message }
            return String(format: message, locale: locale, SiloWellLocalization.text(kind.managerTitleKey, locale: locale))
        }
        guard !issue.path.isEmpty else { return message }
        return String(format: message, locale: locale, issue.path)
    }

    private func loadErrorContext(_ issue: AppsInventoryIssue) -> String? {
        guard !issue.npmPartialReasons.isEmpty else { return nil }
        return issue.npmPartialReasons.map { reason in
            switch reason {
            case .nonzeroExit(let status):
                String(format: SiloWellLocalization.text("apps.error.npmExitStatus", locale: locale), status)
            case .missingVersions(let names):
                String(format: SiloWellLocalization.text("apps.error.npmMissingVersions", locale: locale), names.joined(separator: ", "))
            case .problems(let count):
                String(format: SiloWellLocalization.text("apps.error.npmProblems", locale: locale), count)
            case .invalidEntries(let count):
                String(format: SiloWellLocalization.text("apps.error.npmInvalidEntries", locale: locale), count)
            }
        }.joined(separator: "\n")
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "SiloWell-Apps-Backup.json"
        panel.directoryURL = backupStore.isTestMode ? backupStore.sandboxRoot : nil
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do { try backupStore.write(AppsBackupCodec.document(items: inventory.items), to: url); backupSaved = true }
            catch { showBackupError(error) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = backupStore.isTestMode ? backupStore.sandboxRoot : nil
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let document = try backupStore.read(from: url)
                comparisonState.present(document: document, fileName: url.lastPathComponent)
                backupSaved = false
            }
            catch { showBackupError(error) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func showBackupError(_ error: Error) {
        backupSaved = false
        backupError = (error as? AppsBackupError ?? .io).localizationKey
    }
}

enum AppsAdaptiveGridPolicy {
    static func columns(forContentWidth width: CGFloat) -> [GridItem] {
        if width >= 580 {
            return [GridItem(.flexible(minimum: 250)), GridItem(.flexible(minimum: 250))]
        }
        return [GridItem(.flexible(minimum: 0))]
    }
}
