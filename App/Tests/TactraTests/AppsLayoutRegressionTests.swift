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
        XCTAssertTrue(source.contains(".frame(width: 60, height: 60)"))
    }

    func testFormulaAndCaskRemainCompactListsAndCaskCanBeFilteredByLink() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("private var formulaSection"))
        XCTAssertTrue(source.contains("private var caskSection"))
        XCTAssertTrue(source.contains("LazyVStack(alignment: .leading, spacing: 2)"))
        XCTAssertTrue(source.contains("AppsCaskFilter.linked"))
        XCTAssertTrue(source.contains("AppsCaskFilter.standalone"))
        XCTAssertTrue(source.contains("AppsLibraryPresentation.linkedApplication(for: item, in: inventory.items)"))
        XCTAssertTrue(source.contains("apps.cask.showApplication"))
        XCTAssertTrue(source.contains("apps.cask.counts"))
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
}
