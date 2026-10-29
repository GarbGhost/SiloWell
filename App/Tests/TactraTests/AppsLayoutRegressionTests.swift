import XCTest

final class AppsLayoutRegressionTests: XCTestCase {
    private var sources: URL {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return projectRoot.appendingPathComponent("Sources/TactraApp/Features/Apps", isDirectory: true)
    }

    func testComparisonOwnsOneLocalizedReturnActionOutsideItsScrollRegion() throws {
        let appsView = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let resultsView = try String(contentsOf: sources.appendingPathComponent("AppsBackupResultsView.swift"), encoding: .utf8)

        XCTAssertTrue(appsView.contains(".navigationTitle(SiloWellLocalization.text(backup == nil ? \"apps.title\" : \"apps.backup.title\""))
        XCTAssertFalse(appsView.contains("apps.backup.back"), "The parent must not create a second return control.")
        XCTAssertTrue(appsView.contains("onReturnToApps: returnToAppsList"))
        XCTAssertTrue(appsView.contains("backupNavigation.returnToAppsList()"))
        XCTAssertTrue(appsView.contains("backupNavigation.showComparison(loaded)"))
        XCTAssertTrue(resultsView.contains("Button(action: onReturnToApps)"))
        XCTAssertTrue(resultsView.contains("apps.backup.back.hint"))
        XCTAssertTrue(resultsView.contains("apps.backup.return"))
        XCTAssertFalse(resultsView.contains("apps.backup.title"), "The comparison screen must not repeat the parent navigation title.")

        let returnAction = try XCTUnwrap(resultsView.range(of: "Button(action: onReturnToApps)"))
        let scrollRegion = try XCTUnwrap(resultsView.range(of: "ScrollView {"))
        XCTAssertLessThan(returnAction.lowerBound, scrollRegion.lowerBound,
                          "The return control must stay in the fixed comparison header, above its scroll region.")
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
        XCTAssertTrue(source.contains("onReturnToApps: returnToAppsList"), "The visible comparison button must invoke the parent action.")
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
        XCTAssertTrue(appsView.contains(".help(item.path)"))
        XCTAssertTrue(appsView.contains(".accessibilityLabel(item.path)"))
        XCTAssertFalse(appsView.contains("apps.sourceFolder"))
    }

}
