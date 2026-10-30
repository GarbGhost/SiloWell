import XCTest

final class AppsLayoutRegressionTests: XCTestCase {
    private var sources: URL {
        let projectRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return projectRoot.appendingPathComponent("Sources/TactraApp/Features/Apps", isDirectory: true)
    }

    func testAppsLibraryHasAllAppsHomebrewFiltersAndIndependentScrollableSurfaces() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("AppsLibraryNavigationState.Filter.all"))
        XCTAssertTrue(source.contains("AppsLibraryNavigationState.Filter.applications"))
        XCTAssertTrue(source.contains("AppsLibraryNavigationState.Filter.homebrew"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.sections\")"))
        XCTAssertFalse(source.contains(".id(navigation.filter)"))
        XCTAssertTrue(source.contains("libraryScroll(filter: .all"))
        XCTAssertTrue(source.contains("libraryScroll(filter: .applications"))
        XCTAssertTrue(source.contains("libraryScroll(filter: .homebrew"))
        XCTAssertTrue(source.contains(".sheet(item: $comparisonState.imported)"))
    }

    func testSearchGridListAndSortControlsAreAvailableAndAccessible() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("TextField(SiloWellLocalization.text(\"apps.search\", locale: locale), text: $searchText)"))
        XCTAssertTrue(source.contains("AppsLibraryDisplayMode.grid"))
        XCTAssertTrue(source.contains("AppsLibraryDisplayMode.list"))
        XCTAssertTrue(source.contains("AppsLibrarySortOrder.name"))
        XCTAssertTrue(source.contains("AppsLibrarySortOrder.source"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.viewMode\")"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.search\")"))
        XCTAssertTrue(source.contains("Image(nsImage: AppsIconCache.shared.icon(at: item.path))"))
        XCTAssertTrue(source.contains("AppsApplicationGridPolicy.columns(forContentWidth: width)"))
        XCTAssertTrue(source.contains(".frame(width: 54, height: 54)"))
        XCTAssertTrue(source.contains(".frame(maxWidth: 150, minHeight: 128"))
        XCTAssertTrue(source.contains("Text(\"v\\(item.version)\")"))
        XCTAssertTrue(source.contains(".lineLimit(2)"))
    }

    func testFormulaAndCaskUseResponsiveCompactGridsAndCaskLinkFilter() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("private func formulaSection(width: CGFloat)"))
        XCTAssertTrue(source.contains("private func caskSection(width: CGFloat, presentingFilter: AppsLibraryNavigationState.Filter)"))
        XCTAssertTrue(source.contains("AppsFormulaGridPolicy.columns(forContentWidth: width)"))
        XCTAssertTrue(source.contains("AppsCaskGridPolicy.columns(forContentWidth: width)"))
        XCTAssertTrue(source.contains("formulaTile(item, ordinal: index + 1)"))
        let formulaTile = try XCTUnwrap(source.range(of: "private func formulaTile"))
        let caskTile = try XCTUnwrap(source.range(of: "private func caskTile", range: formulaTile.lowerBound..<source.endIndex))
        let formulaSource = source[formulaTile.lowerBound..<caskTile.lowerBound]
        XCTAssertEqual(formulaSource.components(separatedBy: "Text(item.displayName)").count - 1, 1)
        XCTAssertFalse(formulaSource.contains("managerIdentifier ?? item.path"))
        XCTAssertTrue(source.contains("caskTile(item, ordinal: index + 1, presentingFilter: presentingFilter)"))
        XCTAssertTrue(source.contains("AppsCaskFilter.linked"))
        XCTAssertTrue(source.contains("AppsCaskFilter.standalone"))
        XCTAssertTrue(source.contains("AppsLibraryPresentation.linkedApplication(for: item, in: inventory.items)"))
        XCTAssertTrue(source.contains("Image(systemName: \"info.circle\")"))
        XCTAssertTrue(source.contains("apps.cask.counts"))
        XCTAssertTrue(source.contains("Text(SiloWellLocalization.text(\"apps.section.cask\", locale: locale))"))
        XCTAssertTrue(source.contains("apps.source.caskCount"))
        XCTAssertTrue(source.contains(".pickerStyle(.segmented)"))
    }

    func testApplicationDetailsUseCompactDismissiblePopoversAndTruthfulSource() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains(".sheet(item: $selectedApplication)"))
        XCTAssertGreaterThanOrEqual(source.components(separatedBy: ".popover(isPresented: detailsPresented(for:").count - 1, 3)
        XCTAssertTrue(source.contains("private func detailsPresented(for item: AppsInventoryItem, in filter: AppsLibraryNavigationState.Filter)"))
        XCTAssertTrue(source.contains("Image(systemName: \"xmark.circle.fill\")"))
        XCTAssertTrue(source.contains(".keyboardShortcut(.cancelAction)"))
        XCTAssertTrue(source.contains("apps.applicationDetails.close"))
        XCTAssertTrue(source.contains("selectedApplication = nil"))
        XCTAssertTrue(source.contains("navigation.filter == filter && selectedApplication?.id == item.id"))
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
        XCTAssertTrue(ru.contains("\"apps.section.cask\" = \"Пакеты Homebrew Cask\";"))
        XCTAssertTrue(en.contains("\"apps.section.cask\" = \"Homebrew Cask Packages\";"))
    }

    func testComparisonLayoutAndBackupPanelsRemainUnchanged() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let comparison = try String(contentsOf: sources.appendingPathComponent("AppsBackupResultsView.swift"), encoding: .utf8)
        XCTAssertTrue(comparison.contains("LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width)"))
        XCTAssertTrue(source.contains("enum AppsApplicationGridPolicy"))
        XCTAssertTrue(source.contains("panel.beginSheetModal(for: window, completionHandler: completion)"))
        XCTAssertFalse(source.contains("runModal()"))
        XCTAssertTrue(source.contains("backupStore.writeArchive(items: inventory.items, to: url)"))
        XCTAssertTrue(source.contains("backupStore.readBackup(from: url)"))
        XCTAssertTrue(source.contains("enum AppsAdaptiveGridPolicy"))
    }

    func testAppsApprovedLayoutUsesSharedNativeToolbarAndCompactPageHeader() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let contentView = try String(contentsOf: sources.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ContentView.swift"), encoding: .utf8)

        XCTAssertTrue(contentView.contains("ToolbarItem(placement: .navigation)"))
        XCTAssertTrue(contentView.contains("NSApp.applicationIconImage"))
        XCTAssertTrue(contentView.contains(".toolbarBackground(.visible, for: .windowToolbar)"))
        XCTAssertTrue(source.contains("ToolbarItem(placement: .principal)"))
        XCTAssertTrue(source.contains("ToolbarItemGroup(placement: .primaryAction)"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.toolbar.search\")"))
        XCTAssertTrue(source.contains("private var pageHeader: some View"))
        XCTAssertTrue(source.contains("apps.subtitle"))
        XCTAssertTrue(source.contains("apps.inventorySummary"))
        XCTAssertTrue(source.contains("apps.backup.exportCompact"))
        XCTAssertTrue(source.contains("apps.backup.importCompact"))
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
        XCTAssertTrue(ru.contains("\"apps.title\" = \"Программы\";"))
    }
}
