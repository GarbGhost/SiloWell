import XCTest

final class AppsLayoutRegressionTests: XCTestCase {
    private var sources: URL {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return projectRoot.appendingPathComponent("Sources/TactraApp/Features/Apps", isDirectory: true)
    }

    func testComparisonUsesSingleNavigationTitleAndOffersReturnToInventory() throws {
        let appsView = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let resultsView = try String(contentsOf: sources.appendingPathComponent("AppsBackupResultsView.swift"), encoding: .utf8)

        XCTAssertTrue(appsView.contains(".navigationTitle(SiloWellLocalization.text(backup == nil ? \"apps.title\" : \"apps.backup.title\""))
        XCTAssertTrue(appsView.contains("Button(SiloWellLocalization.text(\"apps.backup.back\""))
        XCTAssertTrue(appsView.contains(".accessibilityHint(SiloWellLocalization.text(\"apps.backup.back.hint\""))
        XCTAssertTrue(appsView.contains("backup = nil"))
        let returnAction = try XCTUnwrap(appsView.range(of: "Button(SiloWellLocalization.text(\"apps.backup.back\""))
        let returnActionEnd = try XCTUnwrap(appsView.range(of: ".frame(maxWidth: .infinity, alignment: .leading)", range: returnAction.upperBound..<appsView.endIndex))
        XCTAssertFalse(appsView[returnAction.lowerBound..<returnActionEnd.upperBound].contains("searchText = \"\""),
                       "Returning to the list must keep the existing search state.")
        XCTAssertFalse(resultsView.contains("apps.backup.title"), "The comparison screen must not repeat the parent navigation title.")
    }

    func testReturnToAppsActionStaysOutsideScrollableComparisonContent() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let actions = try XCTUnwrap(source.range(of: "@ViewBuilder private var backupActions"))
        let importPanel = try XCTUnwrap(source.range(of: "private func importBackup()"))
        let actionSource = String(source[actions.lowerBound..<importPanel.lowerBound])

        XCTAssertTrue(actionSource.contains("Button(SiloWellLocalization.text(\"apps.backup.back\""))
        XCTAssertTrue(actionSource.contains(".frame(maxWidth: .infinity, alignment: .leading)"))
        XCTAssertFalse(actionSource.contains("ScrollView"), "The return action must remain visible while comparison rows scroll.")
        XCTAssertTrue(source.contains("ViewThatFits(in: .horizontal)"), "Import/export actions must adapt to narrow windows.")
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
