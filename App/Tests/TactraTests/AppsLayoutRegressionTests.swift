import XCTest

final class AppsLayoutRegressionTests: XCTestCase {
    private var sources: URL {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return projectRoot.appendingPathComponent("Sources/TactraApp/Features/Apps", isDirectory: true)
    }

    func testComparisonReturnActionClearsWindowToolbarAboveScrollableResults() throws {
        let appsView = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let resultsView = try String(contentsOf: sources.appendingPathComponent("AppsBackupResultsView.swift"), encoding: .utf8)

        XCTAssertTrue(appsView.contains("if let backup {\n                comparisonView(backup)"))
        XCTAssertTrue(appsView.contains(".accessibilityIdentifier(\"apps.backup.pinnedHeader\")"))
        XCTAssertFalse(appsView.contains(".padding(.top, 112)"), "The return action must not be hidden by a large offset below the toolbar.")
        XCTAssertTrue(appsView.contains("private var comparisonReturnButton: some View"))
        XCTAssertTrue(appsView.contains("Button(action: returnToAppsList)"))
        XCTAssertTrue(appsView.contains(".buttonStyle(.borderedProminent)"))
        XCTAssertTrue(appsView.contains(".accessibilityIdentifier(\"apps.backup.return\")"))
        XCTAssertTrue(appsView.contains(".accessibilityLabel(SiloWellLocalization.text(\"apps.backup.back\", locale: locale))"))
        XCTAssertTrue(appsView.contains("AppsBackupResultsView(document: document, items: inventory.items, query: searchText, issues: inventory.issues)"))
        let pinnedHeader = try XCTUnwrap(appsView.range(of: "apps.backup.pinnedHeader"))
        let resultScroll = try XCTUnwrap(resultsView.range(of: "ScrollView {"))
        XCTAssertLessThan(pinnedHeader.lowerBound, appsView.endIndex)
        XCTAssertLessThan(resultScroll.lowerBound, resultsView.endIndex)
        XCTAssertFalse(resultsView.contains("Button(action:"), "The results scroller must not own or obscure the return action.")
        XCTAssertTrue(resultsView.contains("ScrollView {"))
        XCTAssertTrue(appsView.contains("backupNavigation.returnToAppsList()"))
        XCTAssertTrue(appsView.contains("backupNavigation.showComparison(loaded)"))
    }

    func testImportActionsAdaptToNarrowWindowsAndBackKeepsSearchState() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("ViewThatFits(in: .horizontal)"), "Import/export actions must adapt to narrow windows.")
        let returnMethod = try XCTUnwrap(source.range(of: "private func returnToAppsList()"))
        let nextMethod = try XCTUnwrap(source.range(of: "private func exportBackup()", range: returnMethod.upperBound..<source.endIndex))
        XCTAssertFalse(source[returnMethod.lowerBound..<nextMethod.lowerBound].contains("searchText"),
                       "Returning to Apps keeps the current search text.")
    }

    func testRepeatedImportAndBackAreWiredThroughTheNavigationState() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("backupNavigation.showComparison(loaded)"), "Import must enter the comparison state.")
        XCTAssertTrue(source.contains("Button(action: returnToAppsList)"), "The pinned comparison button must invoke the parent action.")
        XCTAssertTrue(source.contains("backupNavigation.returnToAppsList()"), "The parent action must restore the inventory state.")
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
