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
        XCTAssertTrue(appsView.contains("backup = nil"))
        XCTAssertFalse(resultsView.contains("apps.backup.title"), "The comparison screen must not repeat the parent navigation title.")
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
