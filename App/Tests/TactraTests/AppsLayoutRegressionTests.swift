import XCTest

final class AppsLayoutRegressionTests: XCTestCase {
    private var sources: URL {
        let projectRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return projectRoot.appendingPathComponent("Sources/TactraApp/Features/Apps", isDirectory: true)
    }

    func testAppsHasThreeSectionsAndComparisonOnlyAppearsAfterImport() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("AppsBackupNavigationState.Section.macOS"))
        XCTAssertTrue(source.contains("AppsBackupNavigationState.Section.packages"))
        XCTAssertTrue(source.contains("if backup != nil"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.sections\")"))
        XCTAssertTrue(source.contains("navigation.showComparison(try backupStore.read(from: url))"))
        XCTAssertTrue(source.contains(".navigationTitle(SiloWellLocalization.text(\"apps.title\", locale: locale))"))
        XCTAssertFalse(source.contains("apps.backup.return"))
    }

    func testFixedControlsAndSearchArePreservedAcrossSectionSwitching() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("TextField(SiloWellLocalization.text(\"apps.search\", locale: locale), text: $searchText)"))
        XCTAssertTrue(source.contains("ViewThatFits(in: .horizontal)"))
        XCTAssertTrue(source.contains("expandedPackageGroups"))
        let importMethod = try XCTUnwrap(source.range(of: "private func importBackup()"))
        XCTAssertFalse(source[importMethod.lowerBound..<source.endIndex].contains("searchText = \"\""))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.search\")"))
    }

    func testPackagesAreIndependentlyCollapsibleAndErrorsRemainVisible() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("DisclosureGroup(isExpanded: Binding("))
        XCTAssertTrue(source.contains("AppsInventoryKind.homebrewFormula, .homebrewCask, .npmGlobal"))
        XCTAssertTrue(source.contains("loadErrorDescription(issue)"))
        XCTAssertTrue(source.contains(#"apps.packageGroup.\(kind.rawValue)"#))
    }

    func testComparisonPrioritizesMissingAndReviewAndCollapsesInstalled() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsBackupResultsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("rows.filter { $0.status == .missing }"))
        XCTAssertTrue(source.contains("rows.filter { $0.status == .review }"))
        XCTAssertTrue(source.contains("@State private var installedExpanded = false"))
        XCTAssertTrue(source.contains("DisclosureGroup(isExpanded: $installedExpanded)"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.backup.installedGroup\")"))
        XCTAssertTrue(source.contains("ScrollView {"))
    }

    func testMacRowsAreCompactAndExposeTechnicalDetailsAccessibly() throws {
        let source = try String(contentsOf:sources.appendingPathComponent("AppsView.swift"),encoding:.utf8)
        XCTAssertTrue(source.contains("AppsInventoryPresentation.displayPath(item.path, relativeTo: item.sourcePath)"))
        XCTAssertTrue(source.contains(#".help("\(item.displayName) · \(item.bundleIdentifier) · \(item.path)")"#))
        XCTAssertTrue(source.contains(#".accessibilityLabel("\(item.displayName), v\(item.version), \(item.bundleIdentifier), \(item.path)")"#))
        XCTAssertTrue(source.contains("ScrollView {"))
    }
}
