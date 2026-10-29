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
        XCTAssertTrue(source.contains(".id(navigation.section)"), "macOS and package lists must not reuse each other's scroll geometry.")
        XCTAssertTrue(source.contains("navigation.showComparison(try backupStore.read(from: url))"))
        XCTAssertTrue(source.contains(".navigationTitle(SiloWellLocalization.text(\"apps.title\", locale: locale))"))
        XCTAssertFalse(source.contains("apps.backup.return"))
    }

    func testFixedControlsAndSearchArePreservedAcrossSectionSwitching() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("TextField(SiloWellLocalization.text(\"apps.search\", locale: locale), text: $searchText)"))
        XCTAssertTrue(source.contains("ViewThatFits(in: .horizontal)"))
        XCTAssertTrue(source.contains("expandedPackageGroups"))
        XCTAssertTrue(source.contains("inventory.expandedPackageGroups"))
        XCTAssertFalse(source.contains("@State private var expandedPackageGroups"), "Expansion state is owned by the persistent inventory model.")
        let importMethod = try XCTUnwrap(source.range(of: "private func importBackup()"))
        XCTAssertFalse(source[importMethod.lowerBound..<source.endIndex].contains("searchText = \"\""))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.search\")"))
    }

    func testPackageGroupHeadersDistinguishUnavailableFromStaleInventory() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("apps.source.unavailable"))
        XCTAssertTrue(source.contains("apps.source.staleCount"))
        XCTAssertTrue(source.contains("loadErrorDescription(issue)"), "Expanding the group reveals the concrete source error.")
    }

    func testCaskHeadingIsPackageWordingInBothLocalizations() throws {
        let appSources = sources.deletingLastPathComponent().deletingLastPathComponent()
        let ru = try String(contentsOf: appSources.appendingPathComponent("Resources/ru.lproj/Localizable.strings"), encoding: .utf8)
        let en = try String(contentsOf: appSources.appendingPathComponent("Resources/en.lproj/Localizable.strings"), encoding: .utf8)
        XCTAssertTrue(ru.contains("\"apps.section.cask\" = \"Пакеты Homebrew Cask\";"))
        XCTAssertTrue(en.contains("\"apps.section.cask\" = \"Homebrew Cask Packages\";"))
    }

    func testPackagesAreIndependentlyCollapsibleAndErrorsRemainVisible() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("DisclosureGroup(isExpanded: Binding("))
        XCTAssertTrue(source.contains("AppsInventoryKind.homebrewFormula, .homebrewCask, .npmGlobal"))
        XCTAssertTrue(source.contains("loadErrorDescription(issue)"))
        XCTAssertTrue(source.contains(#"apps.packageGroup.\(kind.rawValue)"#))
        XCTAssertFalse(source.contains(".safeAreaInset(edge: .bottom"),
                       "A detail-column safe-area inset destabilized NavigationSplitView after opening the issue disclosure.")
        let packages = try XCTUnwrap(source.range(of: "private var packagesContent:"))
        let emptyState = try XCTUnwrap(source.range(of: "private var emptyState:", range: packages.lowerBound..<source.endIndex))
        let packageLayout = source[packages.lowerBound..<emptyState.lowerBound]
        XCTAssertTrue(packageLayout.contains(".frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)"))
        XCTAssertTrue(packageLayout.contains(".clipped()"))
        let scroll = try XCTUnwrap(packageLayout.range(of: "ScrollView {"))
        let fixedIssueDisclosure = try XCTUnwrap(packageLayout.range(of: "issuesDisclosure", range: scroll.upperBound..<packageLayout.endIndex))
        XCTAssertLessThan(scroll.lowerBound, fixedIssueDisclosure.lowerBound,
                          "The issue row must be a fixed sibling below the clipped package scroller.")
        XCTAssertEqual(source.components(separatedBy: "ScrollView {").count - 1, 2,
                       "macOS and packages each use one vertical scroll view.")
    }

    func testInventoryRowsAreNumberedInDisplayedOrderAndCountsRespectSearch() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("Array(visibleItems.enumerated())"))
        XCTAssertTrue(source.contains("Array(rows.enumerated())"))
        XCTAssertTrue(source.contains("ordinal: index + 1"))
        XCTAssertTrue(source.contains("apps.count.shown"))
        XCTAssertTrue(source.contains("apps.row.number"))
        XCTAssertTrue(source.contains(".accessibilityHidden(true)"))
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
        XCTAssertTrue(source.contains(#".accessibilityLabel("\(String(format: SiloWellLocalization.text("apps.row.number", locale: locale), ordinal)), \(item.displayName), v\(item.version), \(item.bundleIdentifier), \(item.path)")"#))
        XCTAssertTrue(source.contains("ScrollView {"))
    }
}
