import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var inventory: AppsInventoryModel
    @State private var searchText = ""
    @State private var libraryScope = AppsLibraryScope.overview
    @State private var displayMode = AppsLibraryDisplayMode.list
    @State private var applicationSort = AppsSectionSortState()
    @State private var formulaSort = AppsSectionSortState()
    @State private var caskSort = AppsSectionSortState()
    @State private var sortMetadata: [String: AppsSortMetadata] = [:]
    @State private var sortMetadataIsLoading = false
    @State private var sortMetadataGeneration = 0
    @State private var sortMetadataTask: Task<Void, Never>?
    @State private var hoveredMetricKey: String?
    @State private var caskFilter = AppsCaskFilter.all
    @State private var showMissingSourceFirst = false
    @State private var recoveryLinks: AppsRecoveryLinkSession
    @State private var presentedSheet: AppsViewSheet?
    @State private var selectedApplication: AppsInventoryItem?
    @State private var backupError: AppsBackupFailureMessage?
    @State private var backupResultKey: String?
    @State private var issuesPresented = false
    @State private var homebrewInstallConfirmationPresented = false
    @State private var homebrewInstallUnavailable = false
    @State private var homebrewInstallWasCancelled = false
    @State private var homebrewStatusPopoverPresented = false
    @State private var homebrewCopied = false
    @State private var homebrewCopyFeedbackTask: Task<Void, Never>?
    @FocusState private var focusedHomebrewAction: HomebrewAction?
    @StateObject private var homebrewCoordinator: HomebrewInstallationCoordinator
    private let syntheticHomebrewBackend: SyntheticHomebrewInstallationBackend
    private let backupStore: AppsBackupFileStore
    private let isAppsSyntheticReview: Bool
    private let usesScreenshotLayout: Bool
    private let initialScope: AppsLibraryScope

    init(inventory: AppsInventoryModel, isTestMode: Bool, sandboxRoot: URL?,
         isAppsSyntheticReview: Bool = false, usesScreenshotLayout: Bool = false,
         initialScope: AppsLibraryScope = .overview) {
        backupStore = AppsBackupFileStore(isTestMode: isTestMode, sandboxRoot: sandboxRoot)
        self.isAppsSyntheticReview = isAppsSyntheticReview
        self.usesScreenshotLayout = usesScreenshotLayout
        self.initialScope = initialScope
        _libraryScope = State(initialValue: initialScope)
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
        _recoveryLinks = State(initialValue: isTestMode ? AppsRecoveryLinkSession() : AppsRecoveryLinkSession.persistentDefault())
    }

    private var visibleApplications: [AppsInventoryItem] {
        let sorted = AppsLibraryPresentation.sortedApplications(in: inventory.items, query: searchText,
                                                                filter: .all, state: applicationSort, metadata: sortMetadata)
        guard showMissingSourceFirst else { return sorted }
        let missing = sorted.filter { !recoveryLinks.hasKnownRecoverySource(for: $0) }
        let known = sorted.filter { recoveryLinks.hasKnownRecoverySource(for: $0) }
        return missing + known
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
            if isAppsSyntheticReview && !usesScreenshotLayout { syntheticReviewBanner }
            if usesScreenshotLayout {
                screenshotInventoryHeader
                    .zIndex(35)
                screenshotLibraryControls
                    .zIndex(30)
                if initialScope != .homebrew {
                    stickySectionBar
                        .zIndex(25)
                }
            } else {
                pageHeader
            }
            if !visibleIssues.isEmpty { issuesIndicator }
            GeometryReader { geometry in
                libraryScroll(width: geometry.size.width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .zIndex(1)
        }
        .padding(.horizontal, usesScreenshotLayout ? 24 : 14)
        .padding(.top, usesScreenshotLayout ? 0 : 14)
        .padding(.bottom, usesScreenshotLayout ? 14 : 14)
        .navigationTitle("")
        .toolbar {
            if !usesScreenshotLayout {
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
            }
            if !usesScreenshotLayout {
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
        }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case let .recoveryLink(item):
                AppsRecoveryLinkEditor(
                    application: item.displayName,
                    current: recoveryLinks.value(for: item) ?? item.detectedSourceURL,
                    onSave: { value in
                        recoveryLinks.save(value, for: item, in: inventory.items)
                    },
                    onClose: { presentedSheet = nil }
                )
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
            case let .missingSourcesReminder(missingApps, totalApps):
                MissingSourcesReminderSheet(
                    missingApps: missingApps,
                    totalApps: totalApps,
                    recoveryLinks: $recoveryLinks,
                    allItems: inventory.items,
                    locale: locale,
                    onCancel: { presentedSheet = nil },
                    onProceed: {
                        presentedSheet = nil
                        DispatchQueue.main.async { presentExportSavePanel() }
                    }
                )
            }
        }
        .onChange(of: inventory.items) { items in recoveryLinks.reconcile(with: items) }
        .alert(SiloWellLocalization.text("apps.backup.error.title", locale: locale), isPresented: Binding(
            get: { backupError != nil }, set: { if !$0 { backupError = nil } }
        )) {
            Button(SiloWellLocalization.text("apps.backup.ok", locale: locale)) { backupError = nil }
        } message: { Text(backupError?.localizedMessage(locale: locale) ?? SiloWellLocalization.text("apps.backup.error.io", locale: locale)) }
        .onAppear {
            if usesScreenshotLayout {
                if libraryScope == .overview { libraryScope = .applications }
                else if libraryScope == .homebrew { libraryScope = .casks }
                displayMode = .grid
            }
            if !inventory.hasLoaded {
                inventory.refresh(locale: locale)
            }
            refreshSortMetadata(for: inventory.items)
            refreshHomebrew()
        }
        .onChange(of: inventory.items) { items in refreshSortMetadata(for: items) }
        .onChange(of: locale.identifier) { _ in inventory.refresh(locale: locale) }
        .onDisappear { sortMetadataTask?.cancel(); homebrewCoordinator.cancelPendingWork(); inventory.cancelRefresh() }
    }

    private var homebrewStatusPillLabel: String {
        if case let .installed(version, _) = homebrewCoordinator.state {
            return version.isEmpty ? "Homebrew" : "Homebrew \(version)"
        }
        return SiloWellLocalization.text(homebrewStatusKey, locale: locale)
    }

    private var homebrewStatusPill: some View {
        Button { homebrewStatusPopoverPresented = true } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(homebrewStatusColor)
                    .frame(width: 8, height: 8)
                Text(homebrewStatusPillLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)
                Image(systemName: "info.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
            }
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(DownloadsEditorialPalette.cardPaper.opacity(0.95), in: Capsule())
            .overlay(Capsule().strokeBorder(DownloadsEditorialPalette.rule.opacity(0.75), lineWidth: 0.9))
            .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 15))
        .popover(isPresented: $homebrewStatusPopoverPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color(red: 0.85, green: 0.47, blue: 0.02))
                        .frame(width: 34, height: 34)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Homebrew")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(DownloadsEditorialPalette.ink)
                        Text(SiloWellLocalization.text("apps.homebrew.description", locale: locale))
                            .font(.system(size: 11.5))
                            .foregroundStyle(DownloadsEditorialPalette.muted)
                    }
                    Spacer(minLength: 0)
                }

                Rectangle().fill(DownloadsEditorialPalette.rule.opacity(0.55)).frame(height: 1)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Circle().fill(homebrewStatusColor).frame(width: 8, height: 8)
                        Text(SiloWellLocalization.text(homebrewStatusKey, locale: locale))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(DownloadsEditorialPalette.ink)
                        Spacer(minLength: 8)
                        if case let .installed(version, _) = homebrewCoordinator.state, !version.isEmpty {
                            Text(version)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.8))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DownloadsEditorialPalette.rule.opacity(0.22), in: Capsule())
                        }
                    }

                    if case let .installed(_, path) = homebrewCoordinator.state, !path.isEmpty {
                        Text(path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(DownloadsEditorialPalette.muted)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else if case .missing = homebrewCoordinator.state {
                        HomebrewInstallHintView(isRussian: locale.language.languageCode?.identifier == "ru")
                            .padding(.top, 4)
                    } else if case .installFailed = homebrewCoordinator.state {
                        HomebrewInstallHintView(isRussian: locale.language.languageCode?.identifier == "ru")
                            .padding(.top, 4)
                    }
                }
            }
            .padding(16)
            .frame(width: 340, alignment: .leading)
        }
        .accessibilityLabel(SiloWellLocalization.text(homebrewStatusKey, locale: locale))
    }

    private var screenshotInventoryHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            EditorialBrandWordmark(fontSize: 44)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    EditorialSectionSubtitle(
                        text: SiloWellLocalization.text(
                            initialScope == .homebrew ? "downloads.preview.nav.homebrew" : "apps.title",
                            locale: locale
                        ),
                        symbol: initialScope == .homebrew ? "shippingbox.fill" : "square.grid.2x2.fill",
                        color: initialScope == .homebrew
                            ? Color(red: 0.85, green: 0.47, blue: 0.02)
                            : DownloadsEditorialPalette.cobalt,
                        useAnimatedApps: initialScope != .homebrew,
                        useAnimatedBox: initialScope == .homebrew
                    )
                    .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 8)
                backupButtons
            }
        }
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DownloadsEditorialPalette.rule.opacity(0.65)).frame(height: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("apps.screenshot.inventoryHeader")
    }

    private var inventoryCountLine: some View {
        HStack(spacing: 8) {
            if initialScope == .homebrew {
                Text(foundPackagesCountText(formulaCount + caskCounts.installed))
            } else {
                Text(String(format: SiloWellLocalization.text("apps.screenshot.count.applications", locale: locale), applicationCount))
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.76))
    }

    private func foundPackagesCountText(_ count: Int) -> String {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        if isRussian {
            let mod100 = count % 100
            let mod10 = count % 10
            let noun: String
            if mod100 >= 11 && mod100 <= 14 {
                noun = "пакетов"
            } else if mod10 == 1 {
                noun = "пакет"
            } else if mod10 >= 2 && mod10 <= 4 {
                noun = "пакета"
            } else {
                noun = "пакетов"
            }
            return "Найдено \(count) \(noun)"
        }
        return String(format: SiloWellLocalization.text("apps.count.foundPackages", locale: locale), count)
    }

    private var screenshotLibraryControls: some View {
        let searchPlaceholderKey = initialScope == .homebrew
            ? "apps.homebrew.search.placeholder"
            : "apps.search.placeholder"
        return VStack(alignment: .leading, spacing: 10) {
            if initialScope == .homebrew {
                // Row 2: Cask / Formula tabs on left + Homebrew version pill on right
                HStack(alignment: .center, spacing: 8) {
                    screenshotScopeButton(.casks, key: "apps.section.cask", count: caskCounts.installed)
                    screenshotScopeButton(.formulae, key: "apps.section.formula", count: formulaCount)
                    Spacer(minLength: 8)
                    homebrewStatusPill
                }

                // Row 3: Full-width search up to Sort + Refresh
                HStack(spacing: 8) {
                    EditorialSearchField(
                        placeholder: SiloWellLocalization.text(searchPlaceholderKey, locale: locale),
                        text: $searchText,
                        height: 34,
                        clearAccessibilityLabel: SiloWellLocalization.text("apps.search.clear", locale: locale),
                        accessibilityIdentifier: "apps.search",
                        useCommandF: true
                    )
                    .frame(maxWidth: .infinity)

                    if libraryScope == .casks {
                        sortControls(sortState: $caskSort, scope: .casks, caskFilter: $caskFilter)
                    } else if libraryScope == .formulae {
                        sortControls(sortState: $formulaSort, scope: .formulae)
                    }

                    EditorialRefreshButton(
                        size: 32,
                        isRefreshing: inventory.isLoading,
                        isDisabled: inventory.isLoading,
                        helpText: SiloWellLocalization.text("apps.refresh", locale: locale)
                    ) {
                        inventory.refresh(locale: locale)
                    }
                }
                .zIndex(20)
            } else {
                HStack(spacing: 10) {
                    EditorialSearchField(
                        placeholder: SiloWellLocalization.text(searchPlaceholderKey, locale: locale),
                        text: $searchText,
                        height: 36,
                        clearAccessibilityLabel: SiloWellLocalization.text("apps.search.clear", locale: locale),
                        accessibilityIdentifier: "apps.search",
                        useCommandF: true
                    )
                    .frame(maxWidth: .infinity)

                    EditorialRefreshButton(
                        size: 32,
                        isRefreshing: inventory.isLoading,
                        isDisabled: inventory.isLoading,
                        helpText: SiloWellLocalization.text("apps.refresh", locale: locale)
                    ) {
                        inventory.refresh(locale: locale)
                    }
                }
            }
        }
        .accessibilityIdentifier("apps.screenshot.controls")
    }

    private func screenshotScopeButton(_ scope: AppsLibraryScope, key: String, count: Int) -> some View {
        let selected = libraryScope == scope
        return Button { libraryScope = scope } label: {
            HStack(spacing: 7) {
                Text(SiloWellLocalization.text(key, locale: locale))
                    .fontWeight(selected ? .semibold : .medium)
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(selected ? Color.white : DownloadsEditorialPalette.ink.opacity(0.90))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(selected ? Color.white.opacity(0.22) : Color.white.opacity(0.12))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(selected ? 0.28 : 0.20), lineWidth: 0.7)
                    )
            }
            .font(.system(size: 12))
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(
                selected ? DownloadsEditorialPalette.cobalt : DownloadsEditorialPalette.paper.opacity(0.75),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Color.clear : DownloadsEditorialPalette.rule.opacity(0.9), lineWidth: 0.9)
            }
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
        .foregroundStyle(selected ? Color.white : DownloadsEditorialPalette.ink)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("apps.screenshot.scope.\(scope.rawValue)")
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
        let primary = key == "apps.backup.export"
        return Button(action: action) {
            Label(SiloWellLocalization.text(key, locale: locale), systemImage: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .foregroundStyle(primary ? Color.white : Color.primary)
                .background {
                    if primary {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.accentColor.opacity(0.92))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                            )
                    } else {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.clear)
                            .silowellGlassCard(cornerRadius: 9, interactive: false)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 9))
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

    private var stickySectionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if libraryScope == .applications {
                HStack(alignment: .center, spacing: 8) {
                    Text(SiloWellLocalization.text("apps.section.macos", locale: locale))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text("\(applicationCount)")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.90))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
                        .accessibilityLabel(String(format: SiloWellLocalization.text("apps.screenshot.count.applications", locale: locale), applicationCount))
                    if sortMetadataIsLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .help(SiloWellLocalization.text("apps.sort.metadata.loading", locale: locale))
                            .accessibilityLabel(SiloWellLocalization.text("apps.sort.metadata.loading", locale: locale))
                    }
                    Spacer()
                    sortControls(sortState: $applicationSort, scope: .applications)
                }
            } else if libraryScope == .casks {
                HStack(alignment: .center, spacing: 8) {
                    caskFilterButtons
                    Spacer(minLength: 6)
                    sortControls(sortState: $caskSort, scope: .casks)
                }
                .accessibilityIdentifier("apps.cask.filter")
            } else if libraryScope == .formulae {
                HStack(alignment: .center) {
                    Text(SiloWellLocalization.text("apps.section.formula", locale: locale))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    sortControls(sortState: $formulaSort, scope: .formulae)
                }
            }
        }
        .padding(.bottom, 6)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DownloadsEditorialPalette.rule.opacity(0.55)).frame(height: 1)
        }
    }

    private func libraryScroll(width: CGFloat) -> some View {
        SiloWellThinScrollView(
            dynamicTrailingGutter: 14,
            onScrollOffsetChange: { _ in
                if selectedApplication != nil {
                    selectedApplication = nil
                }
            }
        ) {
            VStack(alignment: .leading, spacing: AppsLibraryDesignTokens.sectionGap) {
                if libraryScope == .overview || libraryScope == .applications {
                    applicationSection(width: width)
                }
                if libraryScope == .overview || libraryScope == .formulae || libraryScope == .homebrew {
                    formulaSection(width: width)
                }
                if libraryScope == .overview || libraryScope == .casks || libraryScope == .homebrew {
                    caskSection(width: width)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.leading, 2)
            .padding(.top, usesScreenshotLayout ? 6 : 0)
            .padding(.bottom, usesScreenshotLayout ? 14 : 16)
        }
        .silowellScrollEdgeEffect()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("apps.libraryScroll")
    }

    private func applicationSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !usesScreenshotLayout {
                sectionHeader(symbol: "app.fill", titleKey: "apps.section.macos", count: visibleApplications.count,
                              total: applicationCount, tint: .blue, scope: .applications, package: false,
                              sortState: $applicationSort)
            }
            if inventory.isLoading && inventory.items.isEmpty {
                ProgressView(SiloWellLocalization.text("apps.loading", locale: locale))
            } else if visibleApplications.isEmpty {
                emptyState
            } else if displayMode == .grid {
                let displayed = itemsForCurrentScope(visibleApplications, scope: .applications)
                LazyVGrid(columns: applicationGridColumns(for: width),
                          alignment: .leading, spacing: 14) {
                    ForEach(Array(displayed.enumerated()), id: \.element.id) { index, item in
                        applicationTile(item, ordinal: index + 1)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            } else {
                let displayed = itemsForCurrentScope(visibleApplications, scope: .applications)
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(displayed.enumerated()), id: \.element.id) { index, item in
                        applicationListRow(item, ordinal: index + 1)
                    }
                }
            }
        }
        .sectionPanel(tint: .blue, screenshotStyle: usesScreenshotLayout)
    }

    private func formulaSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !usesScreenshotLayout {
                sectionHeader(symbol: "shippingbox.fill", titleKey: "apps.section.formula", count: visibleFormulae.count,
                              total: formulaCount, tint: .green, scope: .formulae, package: true,
                              sortState: $formulaSort)
            }
            if let issue = inventory.issues.first(where: { $0.kind == .homebrewFormula }) {
                Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if visibleFormulae.isEmpty {
                Text(emptyPackageKey(for: .homebrewFormula))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                let displayed = itemsForCurrentScope(visibleFormulae, scope: .formulae)
                if displayMode == .list {
                    LazyVStack(spacing: 0) {
                        ForEach(displayed, id: \.id) { item in
                            formulaListRow(item)
                        }
                    }
                } else {
                    LazyVGrid(columns: AppsFormulaGridPolicy.columns(forContentWidth: width),
                              alignment: .leading, spacing: 10) {
                        ForEach(displayed, id: \.id) { item in
                            formulaTile(item)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
            }
        }
        .sectionPanel(tint: .green, screenshotStyle: usesScreenshotLayout)
        .accessibilityIdentifier("apps.packageGroup.homebrewFormula")
    }

    private func caskSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !usesScreenshotLayout {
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
            }

            if let issue = inventory.issues.first(where: { $0.kind == .homebrewCask }) {
                Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }

            if visibleCasks.isEmpty {
                Text(emptyPackageKey(for: .homebrewCask))
                    .font(.caption).foregroundStyle(.secondary)
            } else if displayMode == .list {
                LazyVStack(spacing: 0) {
                    ForEach(Array(visibleCasks.enumerated()), id: \.element.id) { index, item in
                        caskListRow(item, ordinal: index + 1)
                    }
                }
            } else {
                LazyVGrid(columns: AppsCaskGridPolicy.columns(forContentWidth: width),
                          alignment: .leading, spacing: 10) {
                    ForEach(Array(visibleCasks.enumerated()), id: \.element.id) { index, item in
                        caskTile(item, ordinal: index + 1)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
            if !usesScreenshotLayout {
                homebrewStatusCard
            }
        }
        .sectionPanel(tint: .orange, screenshotStyle: usesScreenshotLayout)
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

    private func sortControls(
        sortState: Binding<AppsSectionSortState>,
        scope: AppsLibraryScope,
        caskFilter: Binding<AppsCaskFilter>? = nil
    ) -> some View {
        AppsSectionSortControls(state: sortState, locale: locale, accessibilityID: scope.rawValue,
                                caskFilter: caskFilter,
                                missingSourceFirst: scope == .applications ? $showMissingSourceFirst : nil)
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
        let rawLabel = String(format: SiloWellLocalization.text(titleKey, locale: locale), count)
        let labelText = rawLabel
            .components(separatedBy: "·")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? rawLabel
        return Button { caskFilter = filter } label: {
            HStack(spacing: 6) {
                Text(labelText)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(selected ? Color.white : DownloadsEditorialPalette.ink.opacity(0.90))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(selected ? Color.white.opacity(0.22) : Color.white.opacity(0.12))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(selected ? 0.28 : 0.20), lineWidth: 0.7)
                    )
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.accentColor : Color.primary.opacity(0.055),
                        in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: 0.9)
            }
        }
        .buttonStyle(AppsInteractiveButtonStyle())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: caskFilter == filter)
        .help(SiloWellLocalization.text(hintKey, locale: locale))
        .accessibilityLabel(rawLabel)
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

    private func applicationGridColumns(for width: CGFloat) -> [GridItem] {
        guard usesScreenshotLayout else { return AppsApplicationGridPolicy.columns(forContentWidth: width) }
        let count: Int
        if width >= 760 { count = 5 }
        else if width >= 580 { count = 4 }
        else if width >= 420 { count = 3 }
        else { count = 2 }
        return Array(repeating: GridItem(.flexible(minimum: 0), spacing: 14), count: count)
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
            Group {
                if usesScreenshotLayout {
                    VStack(spacing: 6) {
                        appIcon(item, size: 48)
                        Text(item.displayName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DownloadsEditorialPalette.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .top)
                        Text("v\(item.version)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(DownloadsEditorialPalette.muted)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 118, maxHeight: 118, alignment: .center)
                    .silowellGlassCard(cornerRadius: 14, interactive: false)
                    .overlay(alignment: .topTrailing) {
                        if inventory.hasLoaded && !recoveryLinks.hasKnownRecoverySource(for: item) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Color.orange)
                                .shadow(color: Color.black.opacity(0.28), radius: 2, y: 1)
                                .padding(8)
                                .help(locale.language.languageCode?.identifier == "ru"
                                      ? "Не найден источник восстановления — нажмите, чтобы указать ссылку"
                                      : "No recovery source found — click to add a link")
                                .accessibilityLabel(locale.language.languageCode?.identifier == "ru"
                                                    ? "Нет ссылки для восстановления"
                                                    : "Missing recovery link")
                        }
                    }
                } else {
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
                }
            }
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
                appIcon(item, size: 32)
                Text(item.displayName).font(.body.weight(.medium)).lineLimit(1)
                Spacer(minLength: 12)
                Text("v\(item.version)")
                    .font(.caption.monospacedDigit()).foregroundStyle(ScreenshotDesignPalette.muted(colorScheme))
                    .lineLimit(1)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle().fill(ScreenshotDesignPalette.border(colorScheme).opacity(0.7)).frame(height: 1)
            }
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

    private func formulaListRow(_ item: AppsInventoryItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(DownloadsEditorialPalette.muted)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(item.displayName)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .help(item.displayName)
            Spacer(minLength: 8)
            Text("Formula")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(DownloadsEditorialPalette.muted)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(DownloadsEditorialPalette.rule.opacity(0.22), in: Capsule())
            Text("v\(item.version)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 76, alignment: .trailing)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(DownloadsEditorialPalette.cardPaper.opacity(0.94))
        .overlay(alignment: .bottom) {
            Rectangle().fill(DownloadsEditorialPalette.rule.opacity(0.45)).frame(height: 0.7)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.displayName), Formula, v\(item.version)")
    }

    private func caskListRow(_ item: AppsInventoryItem, ordinal: Int) -> some View {
        let linkedApplication = AppsLibraryPresentation.linkedApplication(for: item, in: inventory.items)
        return HStack(spacing: 12) {
            Group {
                if let linkedApplication {
                    appIcon(linkedApplication, size: 26)
                } else {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                        .frame(width: 26, height: 26)
                }
            }
            .accessibilityHidden(true)
            Text(item.displayName)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .help(item.displayName)
            Spacer(minLength: 8)
            Text("Cask")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(DownloadsEditorialPalette.cobalt)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(DownloadsEditorialPalette.paleBlue, in: Capsule())
            Text("v\(item.version)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 76, alignment: .trailing)
                .lineLimit(1)
            if let linkedApplication {
                Button { selectedApplication = linkedApplication } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(AppsInteractiveButtonStyle(cornerRadius: 6))
                .help("\(linkedApplication.displayName) · \(linkedApplication.bundleIdentifier)")
                .accessibilityLabel(SiloWellLocalization.text("apps.cask.showApplication", locale: locale))
                .popover(isPresented: detailsPresented(for: linkedApplication), arrowEdge: .trailing) {
                    applicationDetails(linkedApplication)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(DownloadsEditorialPalette.cardPaper.opacity(0.94))
        .overlay(alignment: .bottom) {
            Rectangle().fill(DownloadsEditorialPalette.rule.opacity(0.45)).frame(height: 0.7)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.displayName), Cask, v\(item.version)")
    }

    private func formulaTile(_ item: AppsInventoryItem) -> some View {
        Button { selectedApplication = item } label: {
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
            .silowellGlassCard(cornerRadius: 12, interactive: false)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(AppsInteractiveButtonStyle())
        .help("\(item.displayName) · v\(item.version)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.displayName), v\(item.version)")
        .accessibilityHint(SiloWellLocalization.text("apps.details.openHint", locale: locale))
        .popover(isPresented: detailsPresented(for: item), arrowEdge: .trailing) {
            applicationDetails(item)
        }
    }

    private func caskTile(_ item: AppsInventoryItem, ordinal: Int) -> some View {
        let linkedApplication = AppsLibraryPresentation.linkedApplication(for: item, in: inventory.items)
        let isLinked = linkedApplication != nil
        let targetItem = linkedApplication ?? item
        let badgeTint: Color = isLinked
            ? Color.accentColor
            : Color(red: 0.88, green: 0.62, blue: 0.22)
        return Button { selectedApplication = targetItem } label: {
            HStack(alignment: .top, spacing: 9) {
                Group {
                    if let linkedApplication {
                        appIcon(linkedApplication, size: 36)
                    } else {
                        Image(systemName: "textformat")
                            .resizable().scaledToFit().padding(5)
                            .foregroundStyle(Color.white.opacity(0.85))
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
                    HStack(spacing: 4) {
                        Image(systemName: isLinked ? "app.badge.checkmark" : "shippingbox")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(SiloWellLocalization.text(isLinked ? "apps.cask.linked" : "apps.cask.standalone", locale: locale))
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isLinked ? Color.white.opacity(0.95) : Color(red: 0.98, green: 0.82, blue: 0.48))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(badgeTint.opacity(isLinked ? 0.34 : 0.20), in: Capsule())
                    .overlay(Capsule().strokeBorder(badgeTint.opacity(isLinked ? 0.55 : 0.38), lineWidth: 0.7))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 104, maxHeight: 104, alignment: .topLeading)
            .silowellGlassCard(cornerRadius: 12, interactive: false, tint: isLinked ? Color.accentColor.opacity(0.08) : nil)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isLinked ? Color.accentColor.opacity(0.38) : Color.white.opacity(0.14),
                        lineWidth: isLinked ? 1.0 : 0.75
                    )
                    .allowsHitTesting(false)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(AppsInteractiveButtonStyle())
        .help("\(targetItem.displayName) · \(targetItem.bundleIdentifier)")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.displayName), v\(item.version)")
        .accessibilityHint(SiloWellLocalization.text("apps.details.openHint", locale: locale))
        .accessibilityIdentifier("apps.cask.\(ordinal)")
        .popover(isPresented: detailsPresented(for: targetItem), arrowEdge: .trailing) {
            applicationDetails(targetItem)
        }
    }

    private func applicationDetails(_ item: AppsInventoryItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                appIcon(item, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                    Text("v\(item.version)")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                }
                .padding(.top, 2)
                Spacer()
                AppDetailCloseButton(
                    helpText: SiloWellLocalization.text("apps.details.close", locale: locale)
                ) {
                    selectedApplication = nil
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("apps.applicationDetails.close")
            }
            Rectangle().fill(DownloadsEditorialPalette.rule.opacity(0.6)).frame(height: 1)
            let isRu = locale.language.languageCode?.identifier == "ru"

            if item.kind == .homebrewFormula || item.kind == .homebrewCask {
                let isCask = item.kind == .homebrewCask
                let rawID = item.managerIdentifier ?? item.displayName
                let token = isCask && rawID.hasPrefix("homebrew:cask:") ? String(rawID.dropFirst("homebrew:cask:".count)) : rawID
                let cmd = isCask ? "brew install --cask \(token)" : "brew install \(token)"
                let packageType: String = {
                    if isCask { return "Homebrew Cask" }
                    if item.isDependency == true { return isRu ? "Зависимость (ставит Homebrew сам)" : "Dependency (installed automatically)" }
                    if item.isDependency == false { return isRu ? "Основной пакет Homebrew" : "Top-level Homebrew formula" }
                    return "Homebrew Formula"
                }()
                detailLine("apps.details.source", value: packageType)
                if let manager = item.managerIdentifier {
                    detailLine("apps.details.managerID", value: manager)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(isRu ? "Команда установки" : "Install command")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                    AppDetailCopyCommandButton(command: cmd, isRu: isRu)
                }
            } else {
                detailLine("apps.details.bundleID", value: item.bundleIdentifier)
                detailLine("apps.details.location", value: item.path)
                let linkPresentation = recoveryLinks.presentation(for: item)
                let manualLink = linkPresentation.value
                let effectiveLink = manualLink ?? item.detectedSourceURL
                let hasAnyLink = effectiveLink != nil
                let isAppStore = item.detectedSourceKind == "appStore"

                if item.installationManager == .homebrewCask {
                    detailLine("apps.details.source", value: confirmedSourceDescription(item))
                } else if manualLink != nil {
                    detailLine("apps.details.source", value: isRu ? "Указана ссылка вручную" : "Added manually")
                } else if isAppStore {
                    detailLine("apps.details.source", value: "Mac App Store")
                } else if item.detectedSourceURL != nil || item.detectedCaskToken != nil {
                    detailLine("apps.details.source", value: isRu ? "Определён автоматически" : "Detected automatically")
                } else {
                    detailLine("apps.details.source", value: confirmedSourceDescription(item))
                }

                let caskTokenFromManager: String? = {
                    guard item.installationManager == .homebrewCask,
                          let manager = item.managerIdentifier,
                          manager.hasPrefix("homebrew:cask:") else { return nil }
                    return String(manager.dropFirst("homebrew:cask:".count))
                }()
                let effectiveCaskToken = caskTokenFromManager ?? item.detectedCaskToken

                if hasAnyLink || isAppStore || effectiveCaskToken != nil {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(manualLink != nil
                             ? (isRu ? "Ссылка для восстановления" : "Recovery link")
                             : (isRu ? "Определено по приложению" : "Detected from app"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DownloadsEditorialPalette.muted)
                        if let raw = effectiveLink, let url = URL(string: raw) {
                            let labelText: String = {
                                if manualLink != nil { return raw }
                                return item.detectedSourceKind == "github" ? "GitHub Releases" : (url.host ?? raw)
                            }()
                            let symbolName: String = {
                                if manualLink != nil { return "link" }
                                return item.detectedSourceKind == "github" ? "arrow.triangle.branch" : "globe"
                            }()
                            Link(destination: url) {
                                AppDetailLinkChipContent(title: labelText, symbol: symbolName, monospaced: false)
                            }
                            .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.97, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
                            .help(raw)
                        } else if isAppStore {
                            Button {
                                let bundleID = item.bundleIdentifier
                                let name = item.displayName
                                Task { @MainActor in
                                    let result = await AppsAppStoreSearch().search(bundleID: bundleID, name: name)
                                    if case let .found(url) = result {
                                        NSWorkspace.shared.open(url)
                                    } else if let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                                              let fallback = URL(string: "macappstore://ax.search.itunes.apple.com/WebObjects/MZSearch.woa/wa/search?term=\(encoded)") {
                                        NSWorkspace.shared.open(fallback)
                                    }
                                }
                            } label: {
                                AppDetailLinkChipContent(
                                    title: isRu ? "Открыть в Mac App Store" : "Open in Mac App Store",
                                    symbol: "bag.fill",
                                    monospaced: false
                                )
                            }
                            .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.97, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
                            .help(isRu ? "Найти и открыть приложение в Mac App Store" : "Find and open app in Mac App Store")
                        }
                        if let token = effectiveCaskToken {
                            let cmd = "brew install --cask \(token)"
                            AppDetailCopyCommandButton(command: cmd, isRu: isRu)
                        }
                    }
                }

                Button {
                    selectedApplication = nil
                    presentedSheet = .recoveryLink(item)
                } label: {
                    Text(SiloWellLocalization.text(hasAnyLink ? "apps.userSource.change" : "apps.userSource.edit", locale: locale))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(DownloadsEditorialPalette.cobalt, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 7))

                if let manager = item.managerIdentifier {
                    detailLine("apps.details.managerID", value: manager)
                }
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

    private var visibleIssues: [AppsInventoryIssue] {
        if initialScope == .homebrew {
            return inventory.issues.filter { $0.kind == .homebrewFormula || $0.kind == .homebrewCask }
        }
        return inventory.issues.filter { $0.kind != .homebrewFormula && $0.kind != .homebrewCask }
    }

    private var issuesIndicator: some View {
        Button { issuesPresented = true } label: {
            Label(String(format: SiloWellLocalization.text("apps.issues.summary", locale: locale), visibleIssues.count),
                  systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(red: 0.78, green: 0.36, blue: 0.04))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.8))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 12))
        .accessibilityLabel(String(format: SiloWellLocalization.text("apps.issues.summary", locale: locale), visibleIssues.count))
        .accessibilityHint(SiloWellLocalization.text("apps.issues.openDetails", locale: locale))
        .accessibilityIdentifier("apps.issues.openDetails")
        .popover(isPresented: $issuesPresented, arrowEdge: .bottom) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(visibleIssues.enumerated()), id: \.offset) { _, issue in
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color(red: 0.82, green: 0.38, blue: 0.05))
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(URL(fileURLWithPath: issue.path).lastPathComponent)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DownloadsEditorialPalette.ink)
                                Text(SiloWellLocalization.text(issue.message, locale: locale))
                                    .font(.system(size: 11))
                                    .foregroundStyle(DownloadsEditorialPalette.muted)
                                Text(issue.path)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(DownloadsEditorialPalette.muted.opacity(0.85))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.orange.opacity(0.22), lineWidth: 0.8))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(minWidth: 300, idealWidth: 360, maxWidth: 440, minHeight: 80, maxHeight: 340)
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
        let allApps = inventory.items.filter {
            $0.kind == .macOSApplication
                && !AppsSystemApplicationPolicy.shouldExclude(path: $0.path, bundleIdentifier: $0.bundleIdentifier)
        }
        let missing = allApps.filter { !recoveryLinks.hasKnownRecoverySource(for: $0) }
        if !missing.isEmpty && !backupStore.isTestMode {
            presentedSheet = .missingSourcesReminder(missing, allApps.count)
            return
        }
        presentExportSavePanel()
    }

    private func presentExportSavePanel() {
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
                inventory.refresh(locale: locale)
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
    case overview, applications, homebrew, formulae, casks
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
    case missingSourcesReminder([AppsInventoryItem], Int)

    var id: String {
        switch self {
        case let .recoveryLink(item): "recovery-link:\(item.id)"
        case let .comparison(imported): "comparison:\(imported.id.uuidString)"
        case let .missingSourcesReminder(_, total): "missing-sources:\(total)"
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
    @State private var isCursorPushed = false
    @FocusState private var isFocused: Bool

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private func setCursor(_ active: Bool) {
        isCursorPushed = false
    }

    var body: some View {
        configuration.label
            .contentShape(shape)
            .brightness(configuration.isPressed ? -0.05 : (isHovered ? 0.05 : 0))
            .overlay {
                if isFocused {
                    shape.strokeBorder(Color.white.opacity(0.85), lineWidth: 2)
                        .padding(-2)
                        .allowsHitTesting(false)
                } else if isHovered {
                    shape.strokeBorder(Color.white.opacity(0.62), lineWidth: 1.3)
                        .allowsHitTesting(false)
                }
            }
            .shadow(
                color: Color.black.opacity(isHovered && !configuration.isPressed && !reduceMotion ? 0.10 : 0),
                radius: isHovered ? 4 : 0,
                x: 0,
                y: isHovered ? 2 : 0
            )
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.95 : (isHovered ? 1.03 : 1)))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
            .onHover { hovering in
                isHovered = hovering
                setCursor(hovering)
            }
            .onDisappear {
                isHovered = false
                setCursor(false)
            }
            .focused($isFocused)
    }
}

private struct AppsSectionSortControls: View {
    @Binding var state: AppsSectionSortState
    let locale: Locale
    let accessibilityID: String
    var caskFilter: Binding<AppsCaskFilter>? = nil
    var missingSourceFirst: Binding<Bool>? = nil

    private var menuOptions: [EditorialNativeMenuOption] {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        var items: [EditorialNativeMenuOption] = []
        if let filter = caskFilter?.wrappedValue {
            items.append(EditorialNativeMenuOption(
                id: "filter:all",
                title: isRussian ? "Показать все" : "Show all",
                isSelected: filter == .all
            ))
            items.append(EditorialNativeMenuOption(
                id: "filter:linked",
                title: isRussian ? "С приложением" : "With app",
                isSelected: filter == .linked
            ))
            items.append(EditorialNativeMenuOption(
                id: "filter:standalone",
                title: isRussian ? "Без приложения" : "Without app",
                isSelected: filter == .standalone
            ))
        }
        if let missingFirst = missingSourceFirst?.wrappedValue {
            items.append(EditorialNativeMenuOption(
                id: "missing:first",
                title: isRussian ? "Без ссылок" : "Missing links",
                isSelected: missingFirst
            ))
        }
        items.append(contentsOf: AppsSectionSortKey.allCases.map { key in
            EditorialNativeMenuOption(
                id: "sort:\(key.rawValue)",
                title: SiloWellLocalization.text(key.titleKey, locale: locale),
                isSelected: state.key == key && (caskFilter?.wrappedValue ?? .all) == .all && !(missingSourceFirst?.wrappedValue ?? false)
            )
        })
        return items
    }

    private var menuTitle: String {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        if let filter = caskFilter?.wrappedValue {
            switch filter {
            case .linked: return isRussian ? "С приложением" : "With app"
            case .standalone: return isRussian ? "Без приложения" : "Without app"
            case .all: break
            }
        }
        if missingSourceFirst?.wrappedValue == true {
            return isRussian ? "Без ссылок" : "Missing links"
        }
        return SiloWellLocalization.text(state.key.titleKey, locale: locale)
    }

    var body: some View {
        HStack(spacing: 6) {
            EditorialNativeMenuButton(
                title: menuTitle,
                options: menuOptions,
                height: 32,
                alignMenuTrailing: true
            ) { chosenID in
                if chosenID == "missing:first", let missingSourceFirst {
                    missingSourceFirst.wrappedValue = true
                } else if chosenID.hasPrefix("sort:") {
                    missingSourceFirst?.wrappedValue = false
                    let raw = String(chosenID.dropFirst(5))
                    if let key = AppsSectionSortKey(rawValue: raw) {
                        state.select(key)
                    }
                } else if chosenID.hasPrefix("filter:"), let caskFilter {
                    let raw = String(chosenID.dropFirst(7))
                    if let filter = AppsCaskFilter(rawValue: raw) {
                        caskFilter.wrappedValue = filter
                    }
                }
            }
            .help(SiloWellLocalization.text("apps.sort", locale: locale))
            .accessibilityLabel(SiloWellLocalization.text(state.key.titleKey, locale: locale))
            .accessibilityValue(SiloWellLocalization.text(state.key.titleKey, locale: locale))
            .accessibilityIdentifier("apps.sort.key.\(accessibilityID)")

            Button { state.toggleDirection() } label: {
                Image(systemName: state.direction == .ascending ? "arrow.up" : "arrow.down")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 32, height: 32)
                    .silowellGlassCard(cornerRadius: 9, interactive: false)
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 9))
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
    func sectionPanel(tint: Color, screenshotStyle: Bool = false) -> some View {
        Group {
            if screenshotStyle {
                self.padding(.vertical, 4)
            } else {
                self.padding(AppsLibraryDesignTokens.sectionInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.sectionRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.sectionRadius, style: .continuous)
                            .strokeBorder(tint.opacity(0.12), lineWidth: 1)
                    }
            }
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

/// Unified close button matching the main window's Liquid Glass close button (red on hover).
private struct AppDetailCloseButton: View {
    let helpText: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(isHovered ? Color.white : DownloadsEditorialPalette.muted)
                .frame(width: 24, height: 24)
                .background(
                    isHovered ? Color(red: 0.92, green: 0.28, blue: 0.28) : Color.white.opacity(0.09),
                    in: Circle()
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isHovered ? Color.white.opacity(0.32) : Color.white.opacity(0.18),
                            lineWidth: 0.75
                        )
                )
                .contentShape(Circle())
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.06, pressScale: 0.92, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 12))
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

/// Unified glass pill/chip for every clickable link or copyable command in app details.
struct HomebrewInstallHintView: View {
    let isRussian: Bool
    @State private var copied = false

    var body: some View {
        let installCmd = HomebrewInstallationChecker.installCommand
        VStack(alignment: .leading, spacing: 8) {
            Text(isRussian
                 ? "Установите Homebrew через официальный сайт или вставьте команду ниже в Терминал:"
                 : "Install Homebrew from the official site or paste the command below into Terminal:")
                .font(.system(size: 11))
                .foregroundStyle(DownloadsEditorialPalette.muted)
                .fixedSize(horizontal: false, vertical: true)

            if let brewURL = URL(string: "https://brew.sh") {
                Link(destination: brewURL) {
                    HStack(spacing: 5) {
                        Image(systemName: "globe")
                            .font(.system(size: 11, weight: .semibold))
                        Text("brew.sh")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(DownloadsEditorialPalette.cobalt)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(DownloadsEditorialPalette.cobalt.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(DownloadsEditorialPalette.cobalt.opacity(0.32), lineWidth: 0.7))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 6))
            }

            HStack(spacing: 6) {
                Text(installCmd)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7))
                    .help(installCmd)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(installCmd, forType: .string)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(copied ? (isRussian ? "Скопировано" : "Copied") : (isRussian ? "Копировать" : "Copy"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(copied ? Color.green.opacity(0.85) : DownloadsEditorialPalette.cobalt, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 7))
            }
        }
    }
}

private struct AppDetailCopyCommandButton: View {
    let command: String
    let isRu: Bool
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                copied = false
            }
        } label: {
            AppDetailLinkChipContent(
                title: copied ? (isRu ? "Скопировано" : "Copied") : command,
                symbol: copied ? "checkmark" : "doc.on.doc",
                monospaced: !copied
            )
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.97, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
        .help(isRu ? "Скопировать команду установки через Homebrew" : "Copy Homebrew install command")
    }
}

private struct AppDetailLinkChipContent: View {
    let title: String
    let symbol: String
    let monospaced: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isHovered ? Color.white : (monospaced ? DownloadsEditorialPalette.muted : Color.accentColor))
            Text(title)
                .font(monospaced ? .system(size: 10.5, design: .monospaced) : .system(size: 12, weight: .semibold))
                .foregroundStyle(isHovered ? Color.white : (monospaced ? DownloadsEditorialPalette.ink.opacity(0.88) : Color.accentColor))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(
            Color.white.opacity(isHovered ? 0.16 : 0.08),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(isHovered ? 0.36 : 0.18), lineWidth: 0.75)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
    }
}

/// Pre-export Liquid Glass sheet highlighting applications without any detected
/// or saved recovery source, allowing inline HTTPS link entry before creating the ZIP.
private struct MissingSourcesReminderSheet: View {
    let missingApps: [AppsInventoryItem]
    let totalApps: Int
    @Binding var recoveryLinks: AppsRecoveryLinkSession
    let allItems: [AppsInventoryItem]
    let locale: Locale
    let onCancel: () -> Void
    let onProceed: () -> Void

    @State private var draftLinks: [String: String] = [:]
    @State private var rowErrors: [String: String] = [:]

    private var isRussian: Bool {
        locale.language.languageCode?.identifier == "ru"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(isRussian
                         ? "У \(missingApps.count) из \(totalApps) приложений нет источника"
                         : "\(missingApps.count) of \(totalApps) apps have no recovery source")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                    Text(isRussian
                         ? "Можно добавить HTTPS-ссылки прямо сейчас — они сохранятся локально и попадут в ZIP-копию."
                         : "Add HTTPS links now — they are saved locally and included in this ZIP backup.")
                        .font(.system(size: 12))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            SiloWellThinScrollView(dynamicTrailingGutter: 16) {
                VStack(spacing: 8) {
                    ForEach(missingApps) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 10) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 24, height: 24)
                                Text(item.displayName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(DownloadsEditorialPalette.ink)
                                    .lineLimit(1)
                                    .frame(minWidth: 110, maxWidth: 150, alignment: .leading)
                                TextField("https://...", text: Binding(
                                    get: { draftLinks[item.id] ?? "" },
                                    set: { newValue in
                                        draftLinks[item.id] = newValue
                                        rowErrors.removeValue(forKey: item.id)
                                    }
                                ))
                                .textFieldStyle(.plain)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(DownloadsEditorialPalette.ink)
                                .padding(.horizontal, 9)
                                .frame(height: 28)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                            }
                            if let errorKey = rowErrors[item.id] {
                                Text(SiloWellLocalization.text(errorKey, locale: locale))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(DownloadsEditorialPalette.coral)
                                    .padding(.leading, 34)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7))
                    }
                }
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 280)

            HStack {
                Spacer()
                Button(action: onCancel) {
                    Text(isRussian ? "Отмена" : "Cancel")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 16))
                .keyboardShortcut(.cancelAction)

                Button {
                    saveDraftsAndProceed()
                } label: {
                    Text(isRussian ? "Создать ZIP-копию" : "Create ZIP backup")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 15)
                        .frame(height: 32)
                        .background(DownloadsEditorialPalette.cobalt, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 16))
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(
            ZStack {
                SiloWellGlassWindowBackdrop(material: .hudWindow)
                Color.black.opacity(0.16)
            }
        )
    }

    private func saveDraftsAndProceed() {
        var hasErrors = false
        for item in missingApps {
            let trimmed = (draftLinks[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let errorKey = recoveryLinks.save(trimmed, for: item, in: allItems) {
                rowErrors[item.id] = errorKey
                hasErrors = true
            }
        }
        if !hasErrors {
            onProceed()
        }
    }
}
