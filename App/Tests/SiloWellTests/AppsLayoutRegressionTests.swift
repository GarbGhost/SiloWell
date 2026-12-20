import XCTest

final class AppsLayoutRegressionTests: XCTestCase {
    private var sources: URL {
        let projectRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return projectRoot.appendingPathComponent("Sources/SiloWellApp/Features/Apps", isDirectory: true)
    }

    func testAppsLibraryKeepsAllThreeSectionsOnOneSharedOverview() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("libraryScroll(width: geometry.size.width)"))
        XCTAssertTrue(source.contains("libraryScope == .overview || libraryScope == .applications"))
        XCTAssertTrue(source.contains("libraryScope == .overview || libraryScope == .formulae"))
        XCTAssertTrue(source.contains("libraryScope == .overview || libraryScope == .casks"))
        XCTAssertFalse(source.contains("apps.sections\""))
        XCTAssertFalse(source.contains("navigation.filter"))
        XCTAssertTrue(source.contains(".sheet(item: $presentedSheet)"))
        XCTAssertEqual(source.components(separatedBy: ".sheet(item:").count - 1, 1)
        XCTAssertTrue(source.contains("case let .recoveryLink(item):"))
        XCTAssertTrue(source.contains("case let .comparison(imported):"))
    }

    func testSearchHasClearControlAndGlobalSortIsRemovedFromToolbar() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("TextField(SiloWellLocalization.text(\"apps.search.placeholder\", locale: locale), text: $searchText)"))
        XCTAssertTrue(source.contains("apps.search.clear"))
        XCTAssertFalse(source.contains("AppsLibrarySortOrder.name"))
        XCTAssertFalse(source.contains("AppsLibrarySortOrder.source"))
        XCTAssertTrue(source.contains("AppsLibraryDisplayMode.grid"))
        XCTAssertTrue(source.contains("AppsLibraryDisplayMode.list"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.viewMode\")"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.search\")"))
        XCTAssertTrue(source.contains("Image(nsImage: AppsIconCache.shared.icon(at: item.path))"))
        XCTAssertTrue(source.contains("AppsApplicationGridPolicy.columns(forContentWidth: width)"))
        XCTAssertTrue(source.contains("appIcon(item, size: 56)"))
        XCTAssertTrue(source.contains(".frame(maxWidth: 190, minHeight: 126"))
        XCTAssertTrue(source.contains("Text(\"v\\(item.version)\")"))
        XCTAssertTrue(source.contains(".lineLimit(2)"))
    }

    func testBackupActionsAreAlwaysVisibleAndUseExistingArchiveHandlers() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("backupButton(\"apps.backup.export\", symbol: \"archivebox\", action: exportBackup)"))
        XCTAssertTrue(source.contains("backupButton(\"apps.backup.import\", symbol: \"square.and.arrow.down\", action: importBackup)"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.backup.export\")"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.backup.import\")"))
        XCTAssertTrue(source.contains("backupStore.writeArchive(items: recoveryLinks.exportItems(inventory.items), to: url,"))
        XCTAssertTrue(source.contains("replacingExisting: true"))
        XCTAssertTrue(source.contains("backupStore.readBackup(from: url)"))
        XCTAssertFalse(source.contains("private var backupActions"))
        XCTAssertFalse(source.contains("Menu { backupActions }"))
    }

    func testAppsSortControlsAreIndependentPerSectionAndMetadataShowsUnknown() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("sortState: $applicationSort"))
        XCTAssertTrue(source.contains("sortState: $formulaSort"))
        XCTAssertTrue(source.contains("sortState: $caskSort"))
        XCTAssertTrue(source.contains("sortMetadataText(for: item, state: applicationSort)"))
        XCTAssertTrue(source.contains("sortMetadataText(for: item, state: formulaSort)"))
        XCTAssertTrue(source.contains("sortMetadataText(for: item, state: caskSort)"))
        XCTAssertTrue(source.contains("apps.sort.value.unknown"))
        XCTAssertTrue(source.contains("Task.detached(priority: .utility)"))
        XCTAssertFalse(source.contains("sortOrder"))
    }

    func testSyntheticReviewUsesMarkedCatalogAndFlatIndependentSortControls() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let inventory = try String(contentsOf: sources.appendingPathComponent("AppsInventory.swift"), encoding: .utf8)
        let catalog = try String(contentsOf: sources.appendingPathComponent("AppsSyntheticReviewCatalog.swift"), encoding: .utf8)

        XCTAssertTrue(source.contains("if isAppsSyntheticReview && !usesScreenshotLayout { syntheticReviewBanner }"))
        XCTAssertTrue(source.contains("inventory.syntheticSortMetadata"))
        XCTAssertTrue(source.contains("if isAppsSyntheticReview {"))
        XCTAssertFalse(source.contains("apps.homebrew.syntheticInstallScenario"))
        XCTAssertTrue(source.contains("Image(systemName: item.syntheticIconName ?? \"app.dashed\")"))
        XCTAssertTrue(source.contains("caskFilterButton(.all"))
        XCTAssertTrue(source.contains("caskFilterButton(.linked"))
        XCTAssertTrue(source.contains("caskFilterButton(.standalone"))
        XCTAssertTrue(source.contains("AppsSectionSortControls(state: sortState"))
        XCTAssertTrue(source.contains("state.toggleDirection()"))
        XCTAssertTrue(source.contains("private func showAllButton(scope: AppsLibraryScope)"))
        XCTAssertTrue(source.contains("libraryScope = isShowingAll ? .overview : scope"))
        XCTAssertFalse(source.contains("Menu { backupActions }"))

        let sortControlsStart = try XCTUnwrap(source.range(of: "private struct AppsSectionSortControls"))
        let sortControls = source[sortControlsStart.lowerBound...]
        XCTAssertTrue(sortControls.contains(".popover(isPresented: $isSortOptionsPresented"))
        XCTAssertTrue(sortControls.contains(".frame(width: 248)"))
        XCTAssertTrue(sortControls.contains(".frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)"))
        XCTAssertTrue(sortControls.contains(".background(.regularMaterial"))
        XCTAssertTrue(sortControls.contains(".strokeBorder(Color.primary.opacity(0.09)"))
        XCTAssertTrue(sortControls.contains("ForEach(AppsSectionSortKey.allCases)"))
        XCTAssertTrue(sortControls.contains(".onExitCommand { isSortOptionsPresented = false }"))
        XCTAssertFalse(sortControls.contains("Menu {"), "Sorting must use the compact anchored popover")
        XCTAssertFalse(sortControls.contains("Picker("), "Sort options must not be nested in a system Picker")

        XCTAssertTrue(inventory.contains("if isAppsSyntheticReview {"))
        XCTAssertTrue(inventory.contains("Deliberately bypass all filesystem, Homebrew, and application discovery."))
        XCTAssertTrue(inventory.contains("items = AppsSyntheticReviewCatalog.items"))
        XCTAssertTrue(catalog.contains("expectedCounts = (applications: 28, formulae: 24, casks: 7"))
        XCTAssertTrue(catalog.contains("dev.strata.app"))
        XCTAssertTrue(catalog.contains("synthetic://"))
    }

    func testHomebrewCardHidesManualAndSyntheticControlsInEveryMode() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let flow = try String(contentsOf: sources.appendingPathComponent("HomebrewInstallationFlow.swift"), encoding: .utf8)
        let cardStart = try XCTUnwrap(source.range(of: "private var homebrewStatusCard: some View"))
        let statusEnd = try XCTUnwrap(source.range(of: "private var homebrewStatusKey", range: cardStart.lowerBound..<source.endIndex))
        let card = source[cardStart.lowerBound..<statusEnd.lowerBound]
        XCTAssertTrue(card.contains("apps.homebrew.install.automatic"))
        XCTAssertTrue(card.contains("apps.homebrew.copy"))
        XCTAssertTrue(card.contains(".disabled(homebrewCoordinator.isBusy)"))
        XCTAssertTrue(card.contains("foregroundStyle(.orange)"))
        XCTAssertTrue(source.contains("case .installed: .green"))
        XCTAssertTrue(source.contains("case .missing, .installFailed: .orange"))
        XCTAssertTrue(source.contains("case .broken: .orange"))
        XCTAssertFalse(source.contains("apps.homebrew.syntheticScenario"))
        XCTAssertFalse(source.contains("apps.homebrew.syntheticInstallScenario"))
        XCTAssertFalse(card.contains("Picker("))
        XCTAssertFalse(card.contains("apps.homebrew.syntheticScenario"))
        XCTAssertFalse(card.contains("apps.homebrew.syntheticInstallScenario"))
        XCTAssertFalse(card.contains("apps.homebrew.refresh"))
        XCTAssertFalse(card.contains("apps.homebrew.diagnose"))
        XCTAssertFalse(card.contains("apps.homebrew.retry"))
        XCTAssertFalse(card.contains("foregroundStyle(.red)"))
        XCTAssertTrue(source.contains("homebrewCoordinator.installConfirmed(true)"))
        XCTAssertTrue(source.contains("NSPasteboard.general.setString(HomebrewInstallationChecker.installCommand, forType: .string)"))
        XCTAssertTrue(source.contains("private var homebrewInstallButton: some View"))
        XCTAssertTrue(source.contains("private var homebrewCopyButton: some View"))
        XCTAssertTrue(source.contains(".background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: AppsLibraryDesignTokens.controlRadius"))
        XCTAssertTrue(source.contains(".focused($focusedHomebrewAction, equals: .install)"))
        XCTAssertTrue(source.contains(".focused($focusedHomebrewAction, equals: .copy)"))
        XCTAssertTrue(source.contains("focusedHomebrewAction == .install ? 0.3 : 0.1"))
        XCTAssertTrue(source.contains("focusedHomebrewAction == .copy ? 0.3 : 0.1"))
        XCTAssertTrue(source.contains("homebrewCopied ? \"apps.homebrew.copy.done\" : \"apps.homebrew.copy\""))
        XCTAssertTrue(source.contains("homebrewCopyFeedbackTask = Task { @MainActor in"))
        XCTAssertTrue(source.contains("if homebrewInstallConfirmationPresented {"))
        XCTAssertTrue(source.contains("apps.homebrew.install.confirmation"))
        XCTAssertTrue(source.contains("apps.homebrew.install.confirm.continue"))
        XCTAssertTrue(source.contains("apps.homebrew.install.confirm.cancel"))
        XCTAssertTrue(source.contains("Color.accentColor, in: RoundedRectangle"))
        XCTAssertTrue(source.contains("foregroundStyle(.white)"))
        XCTAssertTrue(source.contains("focusedHomebrewAction == .confirmContinue"))
        XCTAssertTrue(source.contains("focusedHomebrewAction == .confirmCancel"))
        XCTAssertFalse(source.contains(".confirmationDialog(SiloWellLocalization.text(\"apps.homebrew.install"))
        XCTAssertFalse(source.contains(".alert(SiloWellLocalization.text(\"apps.homebrew.alert"))
        XCTAssertTrue(source.contains("homebrewCoordinator.installConfirmed(true)"))
        XCTAssertFalse(source.contains("confirmationDialog(SiloWellLocalization.text(\"apps.homebrew.install"))
        XCTAssertFalse(source.contains(".alert(SiloWellLocalization.text(\"apps.homebrew.alert"))
        XCTAssertFalse(source.contains("homebrewNotice"))
        XCTAssertTrue(source.contains("install.confirmMessage.test"))
        XCTAssertTrue(source.contains("install.confirmMessage.production"))
        XCTAssertTrue(source.contains("homebrewInstallUnavailable = true"))
        XCTAssertTrue(source.contains("homebrewInstallWasCancelled = true"))
        XCTAssertTrue(source.contains("inventory.refresh(locale: locale)"))
        XCTAssertTrue(source.contains("refreshHomebrew()"))
        XCTAssertTrue(flow.contains("final class UnavailableHomebrewInstallationBackend"))
        XCTAssertTrue(flow.contains("Real installation remains intentionally unavailable"))
        XCTAssertTrue(flow.contains("In-memory only: no process, network, or filesystem access."))
        XCTAssertFalse(flow.contains("Process()"))
        XCTAssertFalse(flow.contains("URLSession"))
    }

    func testFormulaAndCaskUseResponsiveCompactGridsAndCaskLinkFilter() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("private func formulaSection(width: CGFloat)"))
        XCTAssertTrue(source.contains("private func caskSection(width: CGFloat)"))
        XCTAssertTrue(source.contains("AppsFormulaGridPolicy.columns(forContentWidth: width)"))
        XCTAssertTrue(source.contains("AppsCaskGridPolicy.columns(forContentWidth: width)"))
        XCTAssertTrue(source.contains("formulaTile(item)"))
        let formulaTile = try XCTUnwrap(source.range(of: "private func formulaTile"))
        let caskTile = try XCTUnwrap(source.range(of: "private func caskTile", range: formulaTile.lowerBound..<source.endIndex))
        let formulaSource = source[formulaTile.lowerBound..<caskTile.lowerBound]
        XCTAssertEqual(formulaSource.components(separatedBy: "Text(item.displayName)").count - 1, 1)
        XCTAssertFalse(formulaSource.contains("managerIdentifier ?? item.path"))
        XCTAssertTrue(source.contains("caskTile(item, ordinal: index + 1)"))
        XCTAssertTrue(source.contains("caskFilterButton(.linked"))
        XCTAssertTrue(source.contains("caskFilterButton(.standalone"))
        XCTAssertTrue(source.contains("AppsLibraryPresentation.linkedApplication(for: item, in: inventory.items)"))
        XCTAssertTrue(source.contains("Image(systemName: \"info.circle\")"))
        XCTAssertTrue(source.contains("apps.cask.counts"))
        XCTAssertTrue(source.contains("titleKey: \"apps.section.cask\""))
        XCTAssertTrue(source.contains("scope: .casks"))
        XCTAssertTrue(source.contains("appIcon(linkedApplication, size: 36)"))
        XCTAssertTrue(source.contains("apps.source.caskCount"))
        XCTAssertTrue(source.contains("apps.cask.filter.allHint"))
        XCTAssertTrue(source.contains("apps.cask.filter.linkedHint"))
        XCTAssertTrue(source.contains("apps.cask.filter.standaloneHint"))
        XCTAssertTrue(source.contains("ViewThatFits(in: .horizontal)"))
    }

    func testSectionSortControlsSitByTheHeadingAndShowAllIsTheOnlyTrailingAction() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let headerStart = try XCTUnwrap(source.range(of: "private func sectionHeader("))
        let headingStart = try XCTUnwrap(source.range(of: "private func sectionHeading(", range: headerStart.lowerBound..<source.endIndex))
        let header = source[headerStart.lowerBound..<headingStart.lowerBound]

        XCTAssertTrue(header.contains("sectionHeading("))
        XCTAssertTrue(header.contains("sortControls(sortState: sortState, scope: scope)"))
        XCTAssertTrue(header.contains("showAllButton(scope: scope)"))
        XCTAssertFalse(source.contains("sectionHeaderActions"))

        let showAllStart = try XCTUnwrap(source.range(of: "private func showAllButton("))
        let caskFilterStart = try XCTUnwrap(source.range(of: "private func caskFilterButton(", range: showAllStart.lowerBound..<source.endIndex))
        let showAll = source[showAllStart.lowerBound..<caskFilterStart.lowerBound]
        XCTAssertTrue(showAll.contains("Text(SiloWellLocalization.text("))
        XCTAssertTrue(showAll.contains("apps.showAll"))
        XCTAssertTrue(showAll.contains(".background(Color.primary.opacity(0.055)"))
        XCTAssertTrue(showAll.contains(".strokeBorder(Color.primary.opacity(0.1)"))
        XCTAssertFalse(showAll.contains("Label("))
        XCTAssertFalse(showAll.contains("systemImage:"))
    }

    func testCaskCardsWrapNamesAndStatusesWithinFourReadableColumns() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let policy = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let tileStart = try XCTUnwrap(source.range(of: "private func caskTile("))
        let detailsStart = try XCTUnwrap(source.range(of: "private func applicationDetails(", range: tileStart.lowerBound..<source.endIndex))
        let tile = source[tileStart.lowerBound..<detailsStart.lowerBound]

        XCTAssertTrue(tile.contains(".lineLimit(2)"))
        XCTAssertTrue(tile.contains(".fixedSize(horizontal: false, vertical: true)"))
        XCTAssertTrue(tile.contains("apps.cask.linked"))
        XCTAssertTrue(tile.contains("apps.cask.standalone"))
        XCTAssertTrue(tile.contains(".popover(isPresented: detailsPresented(for: linkedApplication)"))
        XCTAssertTrue(policy.contains("static let maximumColumns = 4"))
        XCTAssertTrue(policy.contains("static let minimumCellWidth: CGFloat = 200"))
    }

    func testAppsHeaderFitsBackupButtonsAndUsesCompactStatisticsAndToolbarControls() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let headerStart = try XCTUnwrap(source.range(of: "private var pageHeader: some View"))
        let titleStart = try XCTUnwrap(source.range(of: "private var titleBlock: some View", range: headerStart.lowerBound..<source.endIndex))
        let header = source[headerStart.lowerBound..<titleStart.lowerBound]
        let primaryLayout = try XCTUnwrap(header.range(of: "titleBlock\n                    inventorySummary"))
        XCTAssertNotNil(primaryLayout)
        XCTAssertTrue(header.contains("ViewThatFits(in: .horizontal)"))
        XCTAssertTrue(header.contains("backupButtons"))
        XCTAssertTrue(source.contains(".frame(width: 110, height: 68"))
        XCTAssertTrue(source.contains(".onHover { hovering in"))
        XCTAssertTrue(source.contains("hoveredMetricKey = hovering ? titleKey"))
        XCTAssertTrue(source.contains(".fixedSize(horizontal: true, vertical: false)"))
        XCTAssertTrue(source.contains(".frame(minWidth: 140, idealWidth: 460, maxWidth: 640)"))
        XCTAssertTrue(source.contains(".layoutPriority(1)"))
        XCTAssertTrue(source.contains(".frame(width: 88, height: AppsLibraryDesignTokens.controlHeight)"))
    }

    func testApplicationDetailsUseCompactDismissiblePopoversAndTruthfulSource() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains(".sheet(item: $selectedApplication)"))
        XCTAssertGreaterThanOrEqual(source.components(separatedBy: ".popover(isPresented: detailsPresented(for:").count - 1, 3)
        XCTAssertTrue(source.contains("private func detailsPresented(for item: AppsInventoryItem)"))
        XCTAssertTrue(source.contains("Image(systemName: \"xmark.circle.fill\")"))
        XCTAssertTrue(source.contains(".keyboardShortcut(.cancelAction)"))
        XCTAssertTrue(source.contains("apps.applicationDetails.close"))
        XCTAssertTrue(source.contains("selectedApplication = nil"))
        XCTAssertTrue(source.contains("get: { selectedApplication?.id == item.id }"))
        XCTAssertTrue(source.contains("confirmedSourceDescription(item)"))
        XCTAssertTrue(source.contains("apps.details.sourceUnknown"))
        XCTAssertFalse(source.contains("return AppsInventoryPresentation.displayPath(item.path, relativeTo: item.sourcePath)"))
        XCTAssertTrue(source.contains("apps.details.close"))
    }

    func testPackageErrorsRemainVisibleAndNoNPMUIIsReintroduced() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("apps.source.unavailable"))
        XCTAssertTrue(source.contains("loadErrorDescription(issue)"))
        XCTAssertFalse(source.contains(".npmGlobal"))
        XCTAssertTrue(source.contains(".popover(isPresented: $issuesPresented"))
        XCTAssertTrue(source.contains("apps.issues.openDetails"))
    }

    func testCaskPresentationUsesOnlyConfirmedInventoryProvenance() throws {
        let model = try String(contentsOf: sources.appendingPathComponent("AppsInventory.swift"), encoding: .utf8)
        let merge = try String(contentsOf: sources.appendingPathComponent("AppsPackageInventory.swift"), encoding: .utf8)
        XCTAssertTrue(model.contains("app.installationManager == .homebrewCask"))
        XCTAssertTrue(model.contains("app.managerIdentifier"))
        XCTAssertTrue(merge.contains("linkedCasks.insert(managerIdentifier)"))
        XCTAssertTrue(merge.contains("managerIdentifier: managerIdentifier"))
    }

    func testCaskHeadingUsesPackageWordingInBothLocalizations() throws {
        let appSources = sources.deletingLastPathComponent().deletingLastPathComponent()
        let ru = try String(contentsOf: appSources.appendingPathComponent("Resources/ru.lproj/Localizable.strings"), encoding: .utf8)
        let en = try String(contentsOf: appSources.appendingPathComponent("Resources/en.lproj/Localizable.strings"), encoding: .utf8)
        XCTAssertTrue(ru.contains("\"apps.section.cask\" = \"Homebrew Cask\";"))
        XCTAssertTrue(en.contains("\"apps.section.cask\" = \"Homebrew Cask\";"))
    }

    func testComparisonLayoutAndBackupPanelsRemainUnchanged() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let comparison = try String(contentsOf: sources.appendingPathComponent("AppsBackupResultsView.swift"), encoding: .utf8)
        XCTAssertTrue(comparison.contains("LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width)"))
        XCTAssertTrue(source.contains("enum AppsApplicationGridPolicy"))
        XCTAssertTrue(source.contains("panel.beginSheetModal(for: window, completionHandler: completion)"))
        XCTAssertFalse(source.contains("runModal()"))
        XCTAssertTrue(source.contains("backupStore.writeArchive(items: recoveryLinks.exportItems(inventory.items), to: url,"))
        XCTAssertTrue(source.contains("backupStore.readBackup(from: url)"))
        XCTAssertTrue(source.contains("enum AppsAdaptiveGridPolicy"))
    }

    func testAppsApprovedLayoutUsesSharedNativeToolbarAndCompactPageHeader() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let contentView = try String(contentsOf: sources.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ContentView.swift"), encoding: .utf8)

        XCTAssertTrue(contentView.contains("MainWindowWindowConfigurator()"))
        XCTAssertTrue(contentView.contains("EditorialApplicationShell"))
        XCTAssertTrue(contentView.contains("DownloadsEditorialPalette.paper"))
        XCTAssertTrue(source.contains("ToolbarItem(placement: .principal)"))
        XCTAssertTrue(source.contains("ToolbarItemGroup(placement: .primaryAction)"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.toolbar.search\")"))
        XCTAssertTrue(source.contains("private var pageHeader: some View"))
        XCTAssertTrue(source.contains(".frame(minWidth: 140, idealWidth: 460, maxWidth: 640)"))
        XCTAssertTrue(source.contains("apps.subtitle"))
        XCTAssertTrue(source.contains("apps.inventorySummary"))
        XCTAssertTrue(source.contains("apps.backup.export\""))
        XCTAssertTrue(source.contains("apps.backup.import\""))
        XCTAssertFalse(source.contains("Menu { backupActions }"))
        XCTAssertFalse(source.contains("private var backupActions"))
        XCTAssertTrue(source.contains("apps.showAll"))
        XCTAssertTrue(source.contains("AppsLibraryPreviewPolicy.previewLimit"))
        XCTAssertFalse(source.contains("private var formulaSearch: some View"))
        XCTAssertFalse(source.contains("formulaFilterText"))
        XCTAssertTrue(source.contains("sectionPanel(tint: .blue, screenshotStyle: usesScreenshotLayout)"))
        XCTAssertTrue(source.contains("sectionPanel(tint: .green, screenshotStyle: usesScreenshotLayout)"))
        XCTAssertTrue(source.contains("sectionPanel(tint: .orange, screenshotStyle: usesScreenshotLayout)"))
        XCTAssertTrue(source.contains("libraryScope == .overview ? Array(items.prefix(AppsLibraryPreviewPolicy.previewLimit)) : items"))
        XCTAssertFalse(source.contains("apps.count.shown"))
        XCTAssertTrue(source.contains("apps.count.foundApplications"))
        XCTAssertTrue(source.contains("apps.count.foundPackages"))
    }

    func testApprovedAppsLayoutStringsStayAlignedInRussianAndEnglish() throws {
        let resources = sources.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")
        let ru = try String(contentsOf: resources.appendingPathComponent("ru.lproj/Localizable.strings"), encoding: .utf8)
        let en = try String(contentsOf: resources.appendingPathComponent("en.lproj/Localizable.strings"), encoding: .utf8)

        for key in ["apps.subtitle", "apps.metric.applications", "apps.metric.formula", "apps.metric.cask",
                    "apps.count.foundApplications", "apps.count.foundPackages", "apps.count.filtered",
                    "apps.backup.exportCompact", "apps.backup.importCompact", "apps.cask.filter.allCount",
                    "apps.cask.filter.linkedCount", "apps.cask.filter.standaloneCount"] {
            XCTAssertTrue(ru.contains("\"\(key)\" ="), "Missing Russian localization for \(key)")
            XCTAssertTrue(en.contains("\"\(key)\" ="), "Missing English localization for \(key)")
        }
        XCTAssertTrue(ru.contains("\"apps.title\" = \"Приложения\";"))
        XCTAssertTrue(ru.contains("\"apps.backup.export\" = \"Создать ZIP-копию\";"))
        XCTAssertTrue(ru.contains("\"apps.backup.import\" = \"Загрузить копию\";"))
        XCTAssertTrue(ru.contains("\"apps.cask.filter.linkedCount\" = \"С приложением · %d\";"))
        XCTAssertTrue(ru.contains("\"apps.cask.filter.standaloneCount\" = \"Без приложения · %d\";"))
        XCTAssertTrue(en.contains("\"apps.backup.export\" = \"Create ZIP backup\";"))
        XCTAssertTrue(en.contains("\"apps.backup.import\" = \"Load backup\";"))
        for key in ["apps.showAll", "apps.backToOverview", "apps.backup.actions"] {
            XCTAssertTrue(ru.contains("\"\(key)\" ="))
            XCTAssertTrue(en.contains("\"\(key)\" ="))
        }
    }

    func testAppsInteractiveButtonStyleSupportsHoverPressAndReduceMotion() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("private struct AppsInteractiveButtonStyle: ButtonStyle"))
        XCTAssertTrue(source.contains("@Environment(\\.accessibilityReduceMotion) private var reduceMotion"))
        XCTAssertTrue(source.contains(".brightness(isHovered && !configuration.isPressed ? 0.025 : 0)"))
        XCTAssertTrue(source.contains(".scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)"))
        XCTAssertTrue(source.contains(".onHover { isHovered = $0 }"))
        XCTAssertGreaterThanOrEqual(source.components(separatedBy: ".buttonStyle(AppsInteractiveButtonStyle())").count - 1, 8)
    }
}


final class AppVersionToolbarRegressionTests: XCTestCase {
    func testCommonToolbarReadsVersionFromBundleMetadataAndHidesMissingValues() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let content = try String(contentsOf: root.appendingPathComponent("Sources/SiloWellApp/ContentView.swift"), encoding: .utf8)
        XCTAssertTrue(content.contains("AppVersionMetadata.displayText(from: Bundle.main.infoDictionary ?? [:])"))
        XCTAssertTrue(content.contains("main.toolbar.version"))
        XCTAssertTrue(content.contains("main.toolbar.brand"))
    }
}
