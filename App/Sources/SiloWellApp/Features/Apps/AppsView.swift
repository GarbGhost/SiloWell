import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var inventory: AppsInventoryModel
    @State private var searchText = ""
    @State private var libraryScope = AppsLibraryScope.overview
    @State private var displayMode = AppsLibraryDisplayMode.grid
    @State private var applicationSort = AppsSectionSortState()
    @State private var formulaSort = AppsSectionSortState()
    @State private var caskSort = AppsSectionSortState()
    @State private var sortMetadata: [String: AppsSortMetadata] = [:]
    @State private var sortMetadataIsLoading = false
    @State private var sortMetadataGeneration = 0
    @State private var sortMetadataTask: Task<Void, Never>?
    @State private var hoveredMetricKey: String?
    @State private var caskFilter = AppsCaskFilter.all
    @State private var recoveryLinks = AppsRecoveryLinkSession()
    @State private var presentedSheet: AppsViewSheet?
    @State private var selectedApplication: AppsInventoryItem?
    @State private var backupError: AppsBackupFailureMessage?
    @State private var backupResultKey: String?
    @State private var issuesPresented = false
    @State private var homebrewInstallConfirmationPresented = false
    @State private var homebrewInstallUnavailable = false
    @State private var homebrewInstallWasCancelled = false
    @State private var homebrewCopied = false
    @State private var homebrewCopyFeedbackTask: Task<Void, Never>?
    @FocusState private var focusedHomebrewAction: HomebrewAction?
    @StateObject private var homebrewCoordinator: HomebrewInstallationCoordinator
    private let syntheticHomebrewBackend: SyntheticHomebrewInstallationBackend
    private let backupStore: AppsBackupFileStore
    private let isAppsSyntheticReview: Bool

    init(inventory: AppsInventoryModel, isTestMode: Bool, sandboxRoot: URL?,
         isAppsSyntheticReview: Bool = false) {
        backupStore = AppsBackupFileStore(isTestMode: isTestMode, sandboxRoot: sandboxRoot)
        self.isAppsSyntheticReview = isAppsSyntheticReview
        let syntheticBackend = SyntheticHomebrewInstallationBackend()
        syntheticBackend.setCheckResult(.missing)
        syntheticHomebrewBackend = syntheticBackend
        _homebrewCoordinator = StateObject(wrappedValue: HomebrewInstallationCoordinator(
            backend: isAppsSyntheticReview ? syntheticBackend : UnavailableHomebrewInstallationBackend(),
            checker: isTestMode || isAppsSyntheticReview
                ? { await syntheticBackend.check() }
                : {
                    let checker = HomebrewInstallationChecker()
                    return await Task.detached(priority: .utility) { checker.check() }.value
                }
        ))
        _inventory = ObservedObject(wrappedValue: inventory)
    }

    private var visibleApplications: [AppsInventoryItem] {
        AppsLibraryPresentation.sortedApplications(in: inventory.items, query: searchText,
                                                   filter: .all, state: applicationSort, metadata: sortMetadata)
    }

    private var visibleFormulae: [AppsInventoryItem] {
        AppsLibraryPresentation.sortedFormulae(in: inventory.items, query: searchText,
                                                state: formulaSort, metadata: sortMetadata)
    }

    private var visibleCasks: [AppsInventoryItem] {
        AppsLibraryPresentation.sortedCasks(in: inventory.items, query: searchText,
                                            filter: caskFilter, state: caskSort, metadata: sortMetadata)
    }

    private var applicationCount: Int { inventory.items.filter { $0.kind == .macOSApplication }.count }
    private var formulaCount: Int { inventory.items.filter { $0.kind == .homebrewFormula }.count }
    private var caskCounts: AppsCaskInventoryCounts { AppsCaskInventoryCounts.count(inventory.items) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isAppsSyntheticReview { syntheticReviewBanner }
            pageHeader
            if !inventory.issues.isEmpty { issuesIndicator }
            GeometryReader { geometry in
                libraryScroll(width: geometry.size.width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .clipped()
            }
        }
        .padding(14)
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(SiloWellLocalization.text("apps.search.placeholder", locale: locale), text: $searchText)
                        .textFieldStyle(.plain)
                        .frame(minWidth: 140, idealWidth: 460, maxWidth: 640)
                        .layoutPriority(1)
                        .accessibilityLabel(SiloWellLocalization.text("apps.search.placeholder", locale: locale))
                        .accessibilityIdentifier("apps.search")
                        .keyboardShortcut("f", modifiers: [.command])
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(AppsInteractiveButtonStyle())
                            .help(SiloWellLocalization.text("apps.search.clear", locale: locale))
                            .accessibilityLabel(SiloWellLocalization.text("apps.search.clear", locale: locale))
                            .accessibilityIdentifier("apps.search.clear")
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: AppsLibraryDesignTokens.controlHeight)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
                .accessibilityIdentifier("apps.toolbar.search")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Picker(SiloWellLocalization.text("apps.viewMode", locale: locale), selection: $displayMode) {
                    Image(systemName: "square.grid.2x2").tag(AppsLibraryDisplayMode.grid)
                    Image(systemName: "list.bullet").tag(AppsLibraryDisplayMode.list)
                }
                .pickerStyle(.segmented)
                .frame(width: 88, height: AppsLibraryDesignTokens.controlHeight)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: displayMode)
                .accessibilityLabel(SiloWellLocalization.text("apps.viewMode", locale: locale))
                .accessibilityIdentifier("apps.viewMode")
                Button { inventory.refresh(locale: locale) } label: {
                    Label(SiloWellLocalization.text("apps.refresh", locale: locale), systemImage: "arrow.clockwise")
                }
                .frame(height: AppsLibraryDesignTokens.controlHeight)
                .buttonStyle(AppsInteractiveButtonStyle())
                .help(SiloWellLocalization.text("apps.refresh", locale: locale))
                .accessibilityLabel(SiloWellLocalization.text("apps.refresh", locale: locale))
                .disabled(inventory.isLoading)
            }
        }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case let .recoveryLink(item):
                AppsRecoveryLinkEditor(application: item.displayName, current: recoveryLinks.value(for: item), onSave: { value in
                    recoveryLinks.save(value, for: item, in: inventory.items)
                }, onClose: { presentedSheet = nil })
            case let .comparison(imported):
                AppsBackupResultsView(
                    document: imported.document,
                    fileName: imported.fileName,
                    items: inventory.items,
                    issues: inventory.issues,
                    homebrewCoordinator: homebrewCoordinator,
                    onClose: { presentedSheet = nil }
                )
                .frame(minWidth: 660, minHeight: 500)
            }
        }
        .onChange(of: inventory.items) { items in recoveryLinks.reconcile(with: items) }
        .alert(SiloWellLocalization.text("apps.backup.error.title", locale: locale), isPresented: Binding(
            get: { backupError != nil }, set: { if !$0 { backupError = nil } }
        )) {
            Button(SiloWellLocalization.text("apps.backup.ok", locale: locale)) { backupError = nil }
        } message: { Text(backupError?.localizedMessage(locale: locale) ?? SiloWellLocalization.text("apps.backup.error.io", locale: locale)) }
        .onAppear { inventory.refresh(locale: locale); refreshSortMetadata(for: inventory.items); refreshHomebrew() }
        .onChange(of: inventory.items) { items in refreshSortMetadata(for: items) }
        .onChange(of: locale.identifier) { _ in inventory.refresh(locale: locale) }
        .onDisappear { sortMetadataTask?.cancel(); homebrewCoordinator.cancelPendingWork(); inventory.cancelRefresh() }
    }

    private var pageHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    titleBlock
                    inventorySummary
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                backupButtons
            }
            VStack(alignment: .leading, spacing: 12) {
                titleBlock
                inventorySummary
                backupButtons
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .bottomLeading) {
            if let backupResultKey {
                Text(SiloWellLocalization.text(backupResultKey, locale: locale))
                    .font(.caption).foregroundStyle(.secondary)
                    .offset(y: 19)
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(SiloWellLocalization.text("apps.title", locale: locale))
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(SiloWellLocalization.text("apps.subtitle", locale: locale))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(minWidth: 250, maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("apps.pageHeading")
    }

    private var inventorySummary: some View {
        HStack(spacing: 6) {
            summaryCard(titleKey: "apps.metric.applications", count: applicationCount, symbol: "app.badge", tint: .blue)
            summaryCard(titleKey: "apps.metric.formula", count: formulaCount, symbol: "shippingbox", tint: .green)
            summaryCard(titleKey: "apps.metric.cask", count: caskCounts.installed, symbol: "shippingbox.fill", tint: .orange)
        }
        .accessibilityIdentifier("apps.inventorySummary")
    }

    private func summaryCard(titleKey: String, count: Int, symbol: String, tint: Color) -> some View {
        let isHovered = hoveredMetricKey == titleKey
        let shape = RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.metricRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                Text(count, format: .number).font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
            }
            Text(SiloWellLocalization.text(titleKey, locale: locale))
                .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(width: 110, height: 68, alignment: .leading)
        .padding(.horizontal, 9)
        .background(.thinMaterial, in: shape)
        .background(Color.primary.opacity(isHovered ? 0.045 : 0.012), in: shape)
        .overlay {
            shape.strokeBorder(Color.primary.opacity(isHovered ? 0.15 : 0.075), lineWidth: 1)
        }
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                hoveredMetricKey = hovering ? titleKey : (hoveredMetricKey == titleKey ? nil : hoveredMetricKey)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovered)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(count), \(SiloWellLocalization.text(titleKey, locale: locale))")
    }

    private var backupButtons: some View {
        HStack(spacing: 8) {
            backupButton("apps.backup.export", symbol: "archivebox", action: exportBackup)
                .accessibilityIdentifier("apps.backup.export")
            backupButton("apps.backup.import", symbol: "square.and.arrow.down", action: importBackup)
                .accessibilityIdentifier("apps.backup.import")
        }
    }

    private func backupButton(_ key: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(SiloWellLocalization.text(key, locale: locale), systemImage: symbol)
                .font(.callout.weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .frame(minHeight: AppsLibraryDesignTokens.controlHeight)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                }
        }
        .buttonStyle(AppsInteractiveButtonStyle())
        .disabled(!inventory.hasLoaded || inventory.isLoading)
        .help(SiloWellLocalization.text(key, locale: locale))
    }

    private func refreshSortMetadata(for items: [AppsInventoryItem]) {
        if isAppsSyntheticReview || inventory.isAppsSyntheticReview {
            sortMetadataTask?.cancel()
            sortMetadata = inventory.syntheticSortMetadata
            sortMetadataIsLoading = false
            return
        }
        sortMetadataGeneration += 1
        let generation = sortMetadataGeneration
        sortMetadataTask?.cancel()
        sortMetadataIsLoading = !items.isEmpty
        let roots = inventory.sortMetadataRoots
        sortMetadataTask = Task {
            let result = await Task.detached(priority: .utility) {
                AppsSortMetadataScanner.scan(items: items, roots: roots, isCancelled: { Task.isCancelled })
            }.value
            guard !Task.isCancelled, sortMetadataGeneration == generation else { return }
            sortMetadata = result
            sortMetadataIsLoading = false
        }
    }

    private var syntheticReviewBanner: some View {
        Label(SiloWellLocalization.text("apps.synthetic.banner", locale: locale), systemImage: "flask")
            .font(.callout.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 11)
            .frame(minHeight: 32)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .accessibilityLabel(SiloWellLocalization.text("apps.synthetic.banner", locale: locale))
            .accessibilityIdentifier("apps.synthetic.banner")
    }

    private func libraryScroll(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppsLibraryDesignTokens.sectionGap) {
                if libraryScope == .overview || libraryScope == .applications {
                    applicationSection(width: width)
                }
                if libraryScope == .overview || libraryScope == .formulae {
                    formulaSection(width: width)
                }
                if libraryScope == .overview || libraryScope == .casks {
                    caskSection(width: width)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("apps.libraryScroll")
    }

    private func applicationSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(symbol: "app.fill", titleKey: "apps.section.macos", count: visibleApplications.count,
                          total: applicationCount, tint: .blue, scope: .applications, package: false,
                          sortState: $applicationSort)
            if inventory.isLoading && inventory.items.isEmpty {
                ProgressView(SiloWellLocalization.text("apps.loading", locale: locale))
            } else if visibleApplications.isEmpty {
                emptyState
            } else if displayMode == .grid {
                let displayed = itemsForCurrentScope(visibleApplications, scope: .applications)
                LazyVGrid(columns: AppsApplicationGridPolicy.columns(forContentWidth: width),
                          alignment: .leading, spacing: 14) {
                    ForEach(Array(displayed.enumerated()), id: \.element.id) { index, item in
                        applicationTile(item, ordinal: index + 1)
                    }
                }
            } else {
                let displayed = itemsForCurrentScope(visibleApplications, scope: .applications)
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(displayed.enumerated()), id: \.element.id) { index, item in
                        applicationListRow(item, ordinal: index + 1)
                    }
                }
            }
        }
        .sectionPanel(tint: .blue)
    }

    private func formulaSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(symbol: "shippingbox.fill", titleKey: "apps.section.formula", count: visibleFormulae.count,
                          total: formulaCount, tint: .green, scope: .formulae, package: true,
                          sortState: $formulaSort)
            if let issue = inventory.issues.first(where: { $0.kind == .homebrewFormula }) {
                Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if visibleFormulae.isEmpty {
                Text(emptyPackageKey(for: .homebrewFormula))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                let displayed = itemsForCurrentScope(visibleFormulae, scope: .formulae)
                LazyVGrid(columns: AppsFormulaGridPolicy.columns(forContentWidth: width),
                          alignment: .leading, spacing: 10) {
                    ForEach(displayed, id: \.id) { item in
                        formulaTile(item)
                    }
                }
            }
        }
        .sectionPanel(tint: .green)
        .accessibilityIdentifier("apps.packageGroup.homebrewFormula")
    }

    private func caskSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(symbol: "shippingbox.fill", titleKey: "apps.section.cask", count: visibleCasks.count,
                          total: caskCounts.installed, tint: .orange, scope: .casks, package: true,
                          sortState: $caskSort)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    caskFilterButtons
                    Spacer(minLength: 4)
                    caskCountsSummary
                }
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 4) { caskFilterButtons }
                    caskCountsSummary
                }
            }
            .accessibilityIdentifier("apps.cask.filter")

            if let issue = inventory.issues.first(where: { $0.kind == .homebrewCask }) {
                Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }

            if visibleCasks.isEmpty {
                Text(emptyPackageKey(for: .homebrewCask))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: AppsCaskGridPolicy.columns(forContentWidth: width),
                          alignment: .leading, spacing: 10) {
                    ForEach(Array(visibleCasks.enumerated()), id: \.element.id) { index, item in
                        caskTile(item, ordinal: index + 1)
                    }
                }
            }
            homebrewStatusCard
        }
        .sectionPanel(tint: .orange)
        .accessibilityIdentifier("apps.packageGroup.homebrewCask")
    }

    private var homebrewStatusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 30, height: 30)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Homebrew").font(.headline)
                    Text(SiloWellLocalization.text("apps.homebrew.description", locale: locale))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 7) {
                Circle().fill(homebrewStatusColor)
                    .frame(width: 8, height: 8)
                Text(SiloWellLocalization.text(homebrewStatusKey, locale: locale))
                    .font(.subheadline.weight(.medium))
                if case let .installed(version, path) = homebrewCoordinator.state {
                    Text("· \(version) · \(path)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }

            if case let .warning(key) = HomebrewPlatformSupport.current {
                Label(SiloWellLocalization.text(key, locale: locale), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }

            if homebrewCoordinator.state.checkResult == .missing {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        homebrewInstallButton
                        homebrewCopyButton
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        homebrewInstallButton
                        homebrewCopyButton
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if homebrewInstallConfirmationPresented {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(SiloWellLocalization.text("apps.homebrew.install.confirmTitle", locale: locale))
                            .font(.subheadline.weight(.semibold))
                        Text(SiloWellLocalization.text(isAppsSyntheticReview ? "apps.homebrew.install.confirmMessage.test" : "apps.homebrew.install.confirmMessage.production", locale: locale))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button {
                                homebrewInstallConfirmationPresented = false
                            } label: {
                                Text(SiloWellLocalization.text("apps.homebrew.install.confirm.cancel", locale: locale))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 13)
                                    .frame(minHeight: AppsLibraryDesignTokens.controlHeight)
                                    .frame(maxWidth: .infinity)
                                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous))
                                    .overlay { RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous).strokeBorder(Color.primary.opacity(focusedHomebrewAction == .confirmCancel ? 0.35 : 0.12), lineWidth: focusedHomebrewAction == .confirmCancel ? 2 : 1) }
                            }
                            .buttonStyle(AppsInteractiveButtonStyle())
                            .focused($focusedHomebrewAction, equals: .confirmCancel)
                            .accessibilityIdentifier("apps.homebrew.install.confirm.cancel")
                            Button {
                                homebrewInstallConfirmationPresented = false
                                homebrewInstallWasCancelled = false
                                if isAppsSyntheticReview {
                                    homebrewCoordinator.installConfirmed(true)
                                } else {
                                    homebrewInstallUnavailable = true
                                }
                            } label: {
                                Text(SiloWellLocalization.text("apps.homebrew.install.confirm", locale: locale))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 13)
                                    .frame(minHeight: AppsLibraryDesignTokens.controlHeight)
                                    .frame(maxWidth: .infinity)
                                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous))
                                    .overlay { RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous).strokeBorder(Color.accentColor.opacity(focusedHomebrewAction == .confirmContinue ? 0.75 : 0), lineWidth: focusedHomebrewAction == .confirmContinue ? 2 : 0) }
                            }
                            .buttonStyle(AppsInteractiveButtonStyle())
                            .focused($focusedHomebrewAction, equals: .confirmContinue)
                            .accessibilityIdentifier("apps.homebrew.install.confirm.continue")
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
                    .accessibilityIdentifier("apps.homebrew.install.confirmation")
                }

                if homebrewInstallUnavailable {
                    Label(SiloWellLocalization.text("apps.homebrew.install.unavailable", locale: locale), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("apps.homebrew.install.unavailable.inline")
                }
            }

            if case let .installing(progress) = homebrewCoordinator.state {
                HStack(spacing: 8) {
                    ProgressView(value: progress).frame(maxWidth: 180)
                    Text(SiloWellLocalization.text("apps.homebrew.installing", locale: locale)).font(.caption)
                    Button(SiloWellLocalization.text("apps.homebrew.cancel", locale: locale)) {
                        homebrewCoordinator.cancelInstallation()
                        homebrewInstallWasCancelled = true
                    }
                    .buttonStyle(AppsInteractiveButtonStyle())
                    .accessibilityIdentifier("apps.homebrew.install.cancel")
                }
            }

            if homebrewInstallWasCancelled {
                Label(SiloWellLocalization.text("apps.homebrew.install.error.cancelled", locale: locale), systemImage: "xmark.circle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            if case let .broken(reason) = homebrewCoordinator.state {
                Text(SiloWellLocalization.text(homebrewFailureKey(reason), locale: locale))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if case let .installFailed(reason) = homebrewCoordinator.state {
                Text(SiloWellLocalization.text(homebrewFailureKey(reason), locale: locale))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 1) }
        .accessibilityIdentifier("apps.homebrew.statusCard")
    }

    private var homebrewInstallButton: some View {
        Button(action: beginHomebrewInstall) {
            Label(SiloWellLocalization.text("apps.homebrew.install.automatic", locale: locale), systemImage: "arrow.down.circle")
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(minHeight: AppsLibraryDesignTokens.controlHeight)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous).strokeBorder(Color.primary.opacity(focusedHomebrewAction == .install ? 0.3 : 0.1), lineWidth: focusedHomebrewAction == .install ? 2 : 1) }
        }
        .buttonStyle(AppsInteractiveButtonStyle())
        .focused($focusedHomebrewAction, equals: .install)
        .accessibilityIdentifier("apps.homebrew.install")
        .disabled(homebrewCoordinator.isBusy)
    }

    private var homebrewCopyButton: some View {
        Button(action: copyHomebrewCommand) {
            Label(SiloWellLocalization.text(homebrewCopied ? "apps.homebrew.copy.done" : "apps.homebrew.copy", locale: locale),
                  systemImage: homebrewCopied ? "checkmark.circle.fill" : "doc.on.doc")
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(minHeight: AppsLibraryDesignTokens.controlHeight)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous).strokeBorder(Color.primary.opacity(focusedHomebrewAction == .copy ? 0.3 : 0.1), lineWidth: focusedHomebrewAction == .copy ? 2 : 1) }
        }
        .buttonStyle(AppsInteractiveButtonStyle())
        .focused($focusedHomebrewAction, equals: .copy)
        .accessibilityIdentifier("apps.homebrew.copy")
    }

    private func copyHomebrewCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(HomebrewInstallationChecker.installCommand, forType: .string)
        homebrewCopied = true
        homebrewCopyFeedbackTask?.cancel()
        homebrewCopyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            homebrewCopied = false
            homebrewCopyFeedbackTask = nil
        }
    }

    private var homebrewStatusKey: String {
        switch homebrewCoordinator.state {
        case .checking: "apps.homebrew.status.checking"
        case .installing: "apps.homebrew.status.installing"
        case .missing, .installFailed: "apps.homebrew.status.missing"
        case .installed: "apps.homebrew.status.ready"
        case .broken: "apps.homebrew.status.attention"
        }
    }

    private var homebrewStatusColor: Color {
        switch homebrewCoordinator.state {
        case .installed: .green
        case .missing, .installFailed: .orange
        case .broken: .orange
        case .checking, .installing: .secondary
        }
    }

    private func homebrewFailureKey(_ reason: HomebrewInstallFailure?) -> String {
        switch reason {
        case .unavailable: "apps.homebrew.install.unavailable"
        case .network: "apps.homebrew.install.error.network"
        case .permissions: "apps.homebrew.install.error.permissions"
        case .exitCode: "apps.homebrew.install.error.exit"
        case .timedOut: "apps.homebrew.install.error.timeout"
        case .cancelled: "apps.homebrew.install.error.cancelled"
        case nil: "apps.homebrew.error.check"
        }
    }

    private func beginHomebrewInstall() {
        homebrewInstallUnavailable = false
        homebrewInstallWasCancelled = false
        homebrewInstallConfirmationPresented = true
    }

    private func refreshHomebrew() {
        homebrewCoordinator.refresh()
    }

    private func sectionHeader(symbol: String, titleKey: String, count: Int, total: Int, tint: Color,
                               scope: AppsLibraryScope, package: Bool, sortState: Binding<AppsSectionSortState>) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: 10) {
                    sectionHeading(symbol: symbol, titleKey: titleKey, count: count, total: total,
                                   tint: tint, scope: scope, package: package)
                    sortControls(sortState: sortState, scope: scope)
                }
                Spacer(minLength: 4)
                showAllButton(scope: scope)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    sectionHeading(symbol: symbol, titleKey: titleKey, count: count, total: total,
                                   tint: tint, scope: scope, package: package)
                    Spacer(minLength: 0)
                    showAllButton(scope: scope)
                }
                sortControls(sortState: sortState, scope: scope)
            }
        }
        .accessibilityIdentifier("apps.sectionHeader.\(scope.rawValue)")
    }

    private func sectionHeading(symbol: String, titleKey: String, count: Int, total: Int, tint: Color,
                                scope: AppsLibraryScope, package: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(SiloWellLocalization.text(titleKey, locale: locale)).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                Text(countText(count: count, total: total, package: package))
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier(scope == .casks ? "apps.cask.foundCount" : "apps.count.\(scope.rawValue)")
            }
        }
    }

    private func sortControls(sortState: Binding<AppsSectionSortState>, scope: AppsLibraryScope) -> some View {
        HStack(spacing: 6) {
            if sortMetadataIsLoading {
                ProgressView().controlSize(.small)
                    .help(SiloWellLocalization.text("apps.sort.metadata.loading", locale: locale))
                    .accessibilityLabel(SiloWellLocalization.text("apps.sort.metadata.loading", locale: locale))
            }
            AppsSectionSortControls(state: sortState, locale: locale, accessibilityID: scope.rawValue)
        }
    }

    private func showAllButton(scope: AppsLibraryScope) -> some View {
        let isShowingAll = libraryScope == scope
        return Button {
            libraryScope = isShowingAll ? .overview : scope
        } label: {
            Text(SiloWellLocalization.text(isShowingAll ? "apps.backToOverview" : "apps.showAll", locale: locale))
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .frame(height: AppsLibraryDesignTokens.controlHeight)
                .background(Color.primary.opacity(0.055),
                            in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                }
        }
        .buttonStyle(AppsInteractiveButtonStyle())
        .foregroundStyle(Color.accentColor)
        .accessibilityIdentifier("apps.showAll.\(scope.rawValue)")
    }

    private func caskFilterButton(_ filter: AppsCaskFilter, titleKey: String, hintKey: String, count: Int) -> some View {
        let selected = caskFilter == filter
        return Button { caskFilter = filter } label: {
            Text(String(format: SiloWellLocalization.text(titleKey, locale: locale), count))
                .font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .frame(minHeight: AppsLibraryDesignTokens.controlHeight)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.accentColor : Color.primary.opacity(0.055),
                            in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: 1)
                }
        }
        .buttonStyle(AppsInteractiveButtonStyle())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: caskFilter == filter)
        .help(SiloWellLocalization.text(hintKey, locale: locale))
        .accessibilityLabel(String(format: SiloWellLocalization.text(titleKey, locale: locale), count))
        .accessibilityHint(SiloWellLocalization.text(hintKey, locale: locale))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("apps.cask.filter.\(filter.rawValue)")
    }

    @ViewBuilder
    private var caskFilterButtons: some View {
        caskFilterButton(.all, titleKey: "apps.cask.filter.allCount", hintKey: "apps.cask.filter.allHint", count: caskCounts.installed)
        caskFilterButton(.linked, titleKey: "apps.cask.filter.linkedCount", hintKey: "apps.cask.filter.linkedHint", count: caskCounts.linkedToApplications)
        caskFilterButton(.standalone, titleKey: "apps.cask.filter.standaloneCount", hintKey: "apps.cask.filter.standaloneHint", count: caskCounts.listedSeparately)
    }

    private var caskCountsSummary: some View {
        Text(String(format: SiloWellLocalization.text("apps.source.caskCount", locale: locale),
                    caskCounts.installed, caskCounts.linkedToApplications, caskCounts.listedSeparately))
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            .accessibilityIdentifier("apps.cask.counts")
    }

    private func itemsForCurrentScope(_ items: [AppsInventoryItem], scope: AppsLibraryScope) -> [AppsInventoryItem] {
        libraryScope == .overview ? Array(items.prefix(AppsLibraryPreviewPolicy.previewLimit)) : items
    }

    private func countText(count: Int, total: Int, package: Bool) -> String {
        if !searchText.isEmpty, count != total {
            return String(format: SiloWellLocalization.text("apps.count.filtered", locale: locale), count, total)
        }
        return String(format: SiloWellLocalization.text(package ? "apps.count.foundPackages" : "apps.count.foundApplications", locale: locale), count)
    }

    private func sortMetadataText(for item: AppsInventoryItem, state: AppsSectionSortState) -> String? {
        let metadata = sortMetadata[item.id]
        switch state.key {
        case .name:
            return nil
        case .addedDate:
            guard let date = metadata?.addedDate else {
                return SiloWellLocalization.text("apps.sort.value.unknown", locale: locale)
            }
            return date.formatted(date: .numeric, time: .omitted)
        case .size:
            guard let size = metadata?.sizeBytes else {
                return SiloWellLocalization.text("apps.sort.value.unknown", locale: locale)
            }
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            return formatter.string(fromByteCount: size)
        }
    }

    private func applicationTile(_ item: AppsInventoryItem, ordinal: Int) -> some View {
        Button { selectedApplication = item } label: {
            VStack(spacing: 3) {
                appIcon(item, size: 56)
                Text(item.displayName)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .top)
                Text("v\(item.version)")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                if let metadata = sortMetadataText(for: item, state: applicationSort) {
                    Text(metadata).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .frame(maxWidth: 190, minHeight: 126, maxHeight: 126, alignment: .center)
            .padding(8)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1) }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(AppsInteractiveButtonStyle())
        .help("\(item.displayName) · \(item.bundleIdentifier) · \(item.path)")
        .accessibilityLabel("\(item.displayName), \(item.version), \(item.bundleIdentifier)")
        .accessibilityHint(SiloWellLocalization.text("apps.details.openHint", locale: locale))
        .accessibilityIdentifier("apps.application.\(ordinal)")
        .contextMenu {
            Button(SiloWellLocalization.text(recoveryLinks.presentation(for: item).actionKey, locale: locale)) { presentedSheet = .recoveryLink(item) }
        }
        .popover(isPresented: detailsPresented(for: item), arrowEdge: .trailing) {
            applicationDetails(item)
        }
    }

    private func applicationListRow(_ item: AppsInventoryItem, ordinal: Int) -> some View {
        Button { selectedApplication = item } label: {
            HStack(spacing: 10) {
                Text("\(ordinal)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 28, alignment: .trailing)
                appIcon(item, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName).font(.body.weight(.medium)).lineLimit(1)
                    Text("v\(item.version) · \(sourceDescription(item))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if let metadata = sortMetadataText(for: item, state: applicationSort) {
                        Text(metadata).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppsInteractiveButtonStyle())
        .accessibilityLabel("\(item.displayName), v\(item.version), \(item.bundleIdentifier), \(item.path)")
        .accessibilityIdentifier("apps.application.\(ordinal)")
        .contextMenu {
            Button(SiloWellLocalization.text(recoveryLinks.presentation(for: item).actionKey, locale: locale)) { presentedSheet = .recoveryLink(item) }
        }
        .popover(isPresented: detailsPresented(for: item), arrowEdge: .trailing) {
            applicationDetails(item)
        }
    }

    private func formulaTile(_ item: AppsInventoryItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "shippingbox")
                .font(.system(size: 21, weight: .medium)).foregroundStyle(.primary)
                .frame(width: 30, height: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayName).font(.callout.weight(.medium)).lineLimit(1).help(item.displayName)
                Text("v\(item.version)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                if let metadata = sortMetadataText(for: item, state: formulaSort) {
                    Text(metadata).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.displayName), v\(item.version)")
    }

    private func caskTile(_ item: AppsInventoryItem, ordinal: Int) -> some View {
        let linkedApplication = AppsLibraryPresentation.linkedApplication(for: item, in: inventory.items)
        return HStack(alignment: .top, spacing: 9) {
            Group {
                if let linkedApplication {
                    appIcon(linkedApplication, size: 36)
                } else {
                    Image(systemName: "textformat")
                        .resizable().scaledToFit().padding(5)
                }
            }
            .frame(width: 36, height: 36)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.displayName).font(.callout.weight(.medium)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true).help(item.displayName)
                Text("v\(item.version)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                if let metadata = sortMetadataText(for: item, state: caskSort) {
                    Text(metadata).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
                }
                Label(SiloWellLocalization.text(linkedApplication == nil ? "apps.cask.standalone" : "apps.cask.linked", locale: locale),
                      systemImage: linkedApplication == nil ? "shippingbox" : "app.badge.checkmark")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if let linkedApplication {
                Button { selectedApplication = linkedApplication } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(AppsInteractiveButtonStyle(cornerRadius: 7))
                .help("\(linkedApplication.displayName) · \(linkedApplication.bundleIdentifier)")
                .accessibilityLabel(SiloWellLocalization.text("apps.cask.showApplication", locale: locale))
                .accessibilityHint(SiloWellLocalization.text("apps.details.openHint", locale: locale))
                .popover(isPresented: detailsPresented(for: linkedApplication), arrowEdge: .trailing) {
                    applicationDetails(linkedApplication)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("apps.cask.\(ordinal)")
    }

    private func applicationDetails(_ item: AppsInventoryItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                appIcon(item, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName).font(.title3.weight(.semibold))
                    Text("v\(item.version)").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button { selectedApplication = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(AppsInteractiveButtonStyle(cornerRadius: 7))
                    .help(SiloWellLocalization.text("apps.details.close", locale: locale))
                    .accessibilityLabel(SiloWellLocalization.text("apps.details.close", locale: locale))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("apps.applicationDetails.close")
            }
            Divider()
            detailLine("apps.details.bundleID", value: item.bundleIdentifier)
            detailLine("apps.details.location", value: item.path)
            detailLine("apps.details.source", value: confirmedSourceDescription(item))
            let linkPresentation = recoveryLinks.presentation(for: item)
            if let statusKey = linkPresentation.statusKey, let address = linkPresentation.value {
                VStack(alignment: .leading, spacing: 3) {
                    Text(SiloWellLocalization.text(statusKey, locale: locale)).font(.caption)
                    Text(address).font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(SiloWellLocalization.text(linkPresentation.actionKey, locale: locale)) {
                selectedApplication = nil
                presentedSheet = .recoveryLink(item)
            }.font(.caption)

            if let manager = item.managerIdentifier {
                detailLine("apps.details.managerID", value: manager)
            }
        }
        .padding(16)
        .frame(width: 360, alignment: .topLeading)
        .accessibilityIdentifier("apps.applicationDetails")
    }

    private func detailsPresented(for item: AppsInventoryItem) -> Binding<Bool> {
        Binding(
            get: { selectedApplication?.id == item.id },
            set: { isPresented in
                if !isPresented, selectedApplication?.id == item.id {
                    selectedApplication = nil
                }
            }
        )
    }

    @ViewBuilder
    private func appIcon(_ item: AppsInventoryItem, size: CGFloat) -> some View {
        if isAppsSyntheticReview || inventory.isAppsSyntheticReview {
            Image(systemName: item.syntheticIconName ?? "app.dashed")
                .resizable()
                .scaledToFit()
                .foregroundStyle(Color.accentColor)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(nsImage: AppsIconCache.shared.icon(at: item.path))
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    private func detailLine(_ key: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(SiloWellLocalization.text(key, locale: locale)).font(.caption).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: searchText.isEmpty ? "square.grid.2x2" : "magnifyingglass")
                .font(.largeTitle).foregroundStyle(.secondary)
            Text(searchText.isEmpty ? SiloWellLocalization.text("apps.empty", locale: locale)
                                    : SiloWellLocalization.text("apps.noMatches", locale: locale))
                .font(.headline)
            Text(SiloWellLocalization.text("apps.sourcesHint", locale: locale)).font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }

    private func emptyPackageKey(for kind: AppsInventoryKind) -> String {
        if inventory.issues.contains(where: { $0.kind == kind }) {
            return SiloWellLocalization.text("apps.source.unavailable", locale: locale)
        }
        return searchText.isEmpty ? SiloWellLocalization.text("apps.package.none", locale: locale)
                                  : SiloWellLocalization.text("apps.noMatches", locale: locale)
    }

    private var issuesIndicator: some View {
        Button { issuesPresented = true } label: {
            Label(String(format: SiloWellLocalization.text("apps.issues.summary", locale: locale), inventory.issues.count),
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppsInteractiveButtonStyle(cornerRadius: 6))
        .accessibilityLabel(String(format: SiloWellLocalization.text("apps.issues.summary", locale: locale), inventory.issues.count))
        .accessibilityHint(SiloWellLocalization.text("apps.issues.openDetails", locale: locale))
        .accessibilityIdentifier("apps.issues.openDetails")
        .popover(isPresented: $issuesPresented, arrowEdge: .top) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(inventory.issues.enumerated()), id: \.offset) { _, issue in
                        Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(minWidth: 280, idealWidth: 340, maxWidth: 440, minHeight: 80, maxHeight: 340)
        }
    }

    private func confirmedSourceDescription(_ item: AppsInventoryItem) -> String {
        if item.installationManager == .homebrewCask {
            let name = item.installationManagerName ?? "Homebrew Cask"
            let version = item.installationManagerVersion.map { " · v\($0)" } ?? ""
            let verification = receiptDescription(item.caskReceiptVerification)
            return "\(name)\(version)\(verification)"
        }
        return SiloWellLocalization.text("apps.details.sourceUnknown", locale: locale)
    }

    private func sourceDescription(_ item: AppsInventoryItem) -> String {
        confirmedSourceDescription(item)
    }

    private func receiptDescription(_ verification: AppsCaskReceiptVerification?) -> String {
        let key: String
        switch verification {
        case .verified: key = "apps.cask.receipt.verified"
        case .unverified: key = "apps.cask.receipt.unverified"
        case .stale: key = "apps.cask.receipt.stale"
        case .none: return ""
        }
        return " · \(SiloWellLocalization.text(key, locale: locale))"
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
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "SiloWell-Backup.zip"
        panel.directoryURL = backupStore.isTestMode ? backupStore.sandboxRoot : nil
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                // NSSavePanel returns .OK only after the user confirms replacement of an existing file.
                try backupStore.writeArchive(items: recoveryLinks.exportItems(inventory.items), to: url,
                                             replacingExisting: true)
                backupResultKey = inventory.issues.isEmpty ? "apps.backup.saved" : "apps.backup.savedPartial"
            }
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
        panel.allowedContentTypes = [.zip, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = backupStore.isTestMode ? backupStore.sandboxRoot : nil
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let document = try backupStore.readBackup(from: url)
                presentedSheet = .comparison(AppsBackupImport(document: document, fileName: url.lastPathComponent))
                backupResultKey = nil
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
        backupResultKey = nil
        backupError = AppsBackupFailureMessage(error)
    }
}

enum AppsLibraryScope: String {
    case overview, applications, formulae, casks
}

private enum HomebrewAction: Hashable {
    case install
    case copy
    case confirmCancel
    case confirmContinue
}

private enum AppsViewSheet: Identifiable {
    case recoveryLink(AppsInventoryItem)
    case comparison(AppsBackupImport)

    var id: String {
        switch self {
        case let .recoveryLink(item): "recovery-link:\(item.id)"
        case let .comparison(imported): "comparison:\(imported.id.uuidString)"
        }
    }
}

enum AppsLibraryPreviewPolicy {
    static let previewLimit = 12
}

enum AppsLibraryDesignTokens {
    static let sectionGap: CGFloat = 18
    static let sectionRadius: CGFloat = 18
    static let sectionInset: CGFloat = 12
    static let controlRadius: CGFloat = 12
    static let controlHeight: CGFloat = 34
    static let metricRadius: CGFloat = 12
}

private struct AppsInteractiveButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = AppsLibraryDesignTokens.controlRadius
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        AppsInteractiveButtonStyleBody(
            configuration: configuration,
            cornerRadius: cornerRadius,
            reduceMotion: reduceMotion
        )
    }
}

private struct AppsInteractiveButtonStyleBody: View {
    let configuration: ButtonStyle.Configuration
    let cornerRadius: CGFloat
    let reduceMotion: Bool
    @State private var isHovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    var body: some View {
        configuration.label
            .contentShape(shape)
            .brightness(isHovered && !configuration.isPressed ? 0.025 : 0)
            .overlay {
                shape.strokeBorder(Color.primary.opacity(isHovered ? 0.14 : 0), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: configuration.isPressed ? 0.1 : 0.16), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }
}

private struct AppsSectionSortControls: View {
    @Binding var state: AppsSectionSortState
    let locale: Locale
    let accessibilityID: String
    @State private var isSortOptionsPresented = false

    var body: some View {
        HStack(spacing: 4) {
            Button { isSortOptionsPresented = true } label: {
                HStack(spacing: 5) {
                    Text(SiloWellLocalization.text(state.key.titleKey, locale: locale))
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 9)
                .frame(height: AppsLibraryDesignTokens.controlHeight)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
            }
            .buttonStyle(AppsInteractiveButtonStyle())
            .help(SiloWellLocalization.text("apps.sort", locale: locale))
            .accessibilityLabel(SiloWellLocalization.text(state.key.titleKey, locale: locale))
            .accessibilityValue(SiloWellLocalization.text(state.key.titleKey, locale: locale))
            .accessibilityIdentifier("apps.sort.key.\(accessibilityID)")
            .popover(isPresented: $isSortOptionsPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(AppsSectionSortKey.allCases) { key in
                        Button {
                            state.select(key)
                            isSortOptionsPresented = false
                        } label: {
                            HStack(spacing: 8) {
                                Text(SiloWellLocalization.text(key.titleKey, locale: locale))
                                Spacer(minLength: 12)
                                if state.key == key {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .font(.body)
                            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                            .padding(.horizontal, 8)
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .background(state.key == key ? Color.primary.opacity(0.07) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(AppsInteractiveButtonStyle(cornerRadius: 7))
                        .accessibilityIdentifier("apps.sort.option.\(accessibilityID).\(key.rawValue)")
                    }
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 10)
                .frame(width: 248)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                }
                .onExitCommand { isSortOptionsPresented = false }
            }

            Button { state.toggleDirection() } label: {
                Image(systemName: state.direction == .ascending ? "arrow.up" : "arrow.down")
                    .font(.caption.weight(.semibold))
                    .frame(width: AppsLibraryDesignTokens.controlHeight, height: AppsLibraryDesignTokens.controlHeight)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
            }
            .buttonStyle(AppsInteractiveButtonStyle())
            .help(SiloWellLocalization.text(directionTitleKey, locale: locale))
            .accessibilityLabel(SiloWellLocalization.text(directionTitleKey, locale: locale))
            .accessibilityIdentifier("apps.sort.direction.\(accessibilityID)")
        }
    }

    private var directionTitleKey: String {
        switch (state.key, state.direction) {
        case (.name, .ascending): "apps.sort.direction.nameAscending"
        case (.name, .descending): "apps.sort.direction.nameDescending"
        case (.addedDate, .ascending): "apps.sort.direction.dateAscending"
        case (.addedDate, .descending): "apps.sort.direction.dateDescending"
        case (.size, .ascending): "apps.sort.direction.sizeAscending"
        case (.size, .descending): "apps.sort.direction.sizeDescending"
        }
    }
}

private extension View {
    func sectionPanel(tint: Color) -> some View {
        padding(AppsLibraryDesignTokens.sectionInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.sectionRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.sectionRadius, style: .continuous)
                    .strokeBorder(tint.opacity(0.12), lineWidth: 1)
            }
    }
}

enum AppsApplicationGridPolicy {
    static let minimumCellWidth: CGFloat = 174
    static let spacing: CGFloat = 12
    static let maximumColumns = 6

    static func columnCount(forContentWidth width: CGFloat) -> Int {
        guard width > 0 else { return 1 }
        let fit = Int((width + spacing) / (minimumCellWidth + spacing))
        return min(maximumColumns, max(1, fit))
    }

    static func columns(forContentWidth width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: minimumCellWidth, maximum: 210), spacing: spacing),
              count: columnCount(forContentWidth: width))
    }
}

enum AppsFormulaGridPolicy {
    static func columnCount(forContentWidth width: CGFloat) -> Int {
        min(6, max(1, Int((width + 12) / (190 + 12))))
    }

    static func columns(forContentWidth width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10), count: columnCount(forContentWidth: width))
    }
}

enum AppsCaskGridPolicy {
    static let minimumCellWidth: CGFloat = 200
    static let spacing: CGFloat = 10
    static let maximumColumns = 4

    static func columnCount(forContentWidth width: CGFloat) -> Int {
        guard width > 0 else { return 1 }
        let fit = Int((width + spacing) / (minimumCellWidth + spacing))
        return min(maximumColumns, max(1, fit))
    }

    static func columns(forContentWidth width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: minimumCellWidth), spacing: spacing), count: columnCount(forContentWidth: width))
    }
}

/// The denser catalog grid uses AppsApplicationGridPolicy so the backup
/// comparison layout does not change.
enum AppsAdaptiveGridPolicy {
    static func columns(forContentWidth width: CGFloat) -> [GridItem] {
        if width >= 580 {
            return [GridItem(.flexible(minimum: 250)), GridItem(.flexible(minimum: 250))]
        }
        return [GridItem(.flexible(minimum: 0))]
    }
}
