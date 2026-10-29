import XCTest

final class AppsLayoutRegressionTests: XCTestCase {
    private var sources: URL {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return projectRoot.appendingPathComponent("Sources/TactraApp/Features/Apps", isDirectory: true)
    }

    func testComparisonUsesInSectionPickerBelowStableAppsToolbarTitle() throws {
        let appsView = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let resultsView = try String(contentsOf: sources.appendingPathComponent("AppsBackupResultsView.swift"), encoding: .utf8)

        XCTAssertTrue(appsView.contains("if backup != nil"))
        XCTAssertTrue(appsView.contains(".pickerStyle(.segmented)"))
        XCTAssertTrue(appsView.contains(".accessibilityIdentifier(\"apps.backup.sectionPicker\")"))
        XCTAssertTrue(appsView.contains(".navigationTitle(SiloWellLocalization.text(\"apps.title\", locale: locale))"))
        XCTAssertFalse(appsView.contains("apps.backup.return"), "Comparison must not depend on a toolbar-overlapped back button.")
        XCTAssertTrue(appsView.contains("AppsBackupResultsView(document: document, items: inventory.items, query: searchText, issues: inventory.issues)"))
        let resultScroll = try XCTUnwrap(resultsView.range(of: "ScrollView {"))
        XCTAssertLessThan(resultScroll.lowerBound, resultsView.endIndex)
        XCTAssertTrue(resultsView.contains("ScrollView {"))
        XCTAssertTrue(appsView.contains("backupNavigation.showComparison(loaded)"))
    }

    func testImportActionsAdaptToNarrowWindowsAndSwitchingKeepsSearchState() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("ViewThatFits(in: .horizontal)"), "Import/export actions must adapt to narrow windows.")
        let importMethod = try XCTUnwrap(source.range(of: "private func importBackup()"))
        XCTAssertFalse(source[importMethod.lowerBound..<source.endIndex].contains("searchText = \"\""),
                       "Importing or switching sections must keep the current search.")
        XCTAssertTrue(source.contains("backupNavigation.select($0)"))
    }

    func testRepeatedImportAndBackAreWiredThroughTheNavigationState() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("backupNavigation.showComparison(loaded)"), "Import must enter the comparison state.")
        XCTAssertTrue(source.contains("backupNavigation.select($0)"), "The segment must switch between the list and comparison.")
    }

    func testAppNamesWrapAndBothListsKeepTheirOwnScrollRegion() throws {
        let appsView = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let resultsView = try String(contentsOf: sources.appendingPathComponent("AppsBackupResultsView.swift"), encoding: .utf8)

        XCTAssertTrue(appsView.contains("Text(item.displayName)"))
        XCTAssertTrue(appsView.contains(".fixedSize(horizontal: false, vertical: true)"))
        XCTAssertTrue(appsView.contains("ScrollView {"))
        XCTAssertTrue(resultsView.contains("Text(row.entry.name)"))
        XCTAssertTrue(resultsView.contains(".fixedSize(horizontal: false, vertical: true).textSelection(.enabled)"))
        XCTAssertTrue(resultsView.contains("ScrollView {"))
        XCTAssertTrue(resultsView.contains(".frame(maxHeight: .infinity)"))
    }
    func testInventoryIssuesAreCollapsedWithoutBeingDropped() throws {
        let appsView = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)

        XCTAssertTrue(appsView.contains("DisclosureGroup(isExpanded: $issuesExpanded)"))
        XCTAssertTrue(appsView.contains("ForEach(Array(inventory.issues.enumerated())"))
        XCTAssertTrue(appsView.contains("inventory.issues.count"))
        XCTAssertTrue(appsView.contains("apps.issues.summary"))
    }

    func testAppRowsAvoidRepeatingSourceFolderAndExposeFullPath() throws {
        let appsView = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)

        XCTAssertTrue(appsView.contains("AppsInventoryPresentation.displayPath(item.path, relativeTo: item.sourcePath)"))
        XCTAssertTrue(appsView.contains(".truncationMode(.middle)"))
        XCTAssertTrue(appsView.contains(".help(item.kind == .macOSApplication ? item.path : SiloWellLocalization.text(item.kind.managerTitleKey, locale: locale))"))
        XCTAssertTrue(appsView.contains(".accessibilityLabel(item.kind == .macOSApplication ? item.path : SiloWellLocalization.text(item.kind.managerTitleKey, locale: locale))"))
        XCTAssertFalse(appsView.contains("apps.sourceFolder"))
    }

    func testAppsListGroupsAllFourInventorySources() throws {
        let appsView = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let inventory = try String(contentsOf: sources.appendingPathComponent("AppsInventory.swift"), encoding: .utf8)
        let packageInventory = try String(contentsOf: sources.appendingPathComponent("AppsPackageInventory.swift"), encoding: .utf8)
        XCTAssertTrue(appsView.contains("ForEach(AppsInventoryKind.allCases)"))
        XCTAssertTrue(appsView.contains("Section {"))
        XCTAssertTrue(inventory.contains("kind: AppsInventoryKind = .macOSApplication"))
        XCTAssertTrue(packageInventory.contains("case homebrewFormula"))
        XCTAssertTrue(packageInventory.contains("case homebrewCask"))
        XCTAssertTrue(packageInventory.contains("case npmGlobal"))
    }

}
