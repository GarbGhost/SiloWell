import XCTest

final class AppsLayoutRegressionTests: XCTestCase {
    private var sources: URL {
        let projectRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return projectRoot.appendingPathComponent("Sources/TactraApp/Features/Apps", isDirectory: true)
    }

    func testAppsHasTwoInventorySectionsAndComparisonUsesAnIndependentSheet() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("AppsBackupNavigationState.Section.macOS"))
        XCTAssertTrue(source.contains("AppsBackupNavigationState.Section.packages"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"apps.sections\")"))
        XCTAssertFalse(source.contains(".id(navigation.section)"), "Changing tabs must not destroy and recreate the scroll containers.")
        XCTAssertTrue(source.contains("ZStack {"), "Each tab keeps its own scroll view mounted to retain its scroll position.")
        XCTAssertTrue(source.contains(".opacity(navigation.section == .macOS ? 1 : 0)"))
        XCTAssertTrue(source.contains(".opacity(navigation.section == .packages ? 1 : 0)"))
        XCTAssertFalse(source.contains("navigation.section == .comparison"))
        XCTAssertTrue(source.contains(".sheet(item: $comparisonState.imported)"))
        XCTAssertTrue(source.contains("comparisonState.present(document: document, fileName: url.lastPathComponent)"))
        XCTAssertTrue(source.contains(".navigationTitle(SiloWellLocalization.text(\"apps.title\", locale: locale))"))
        XCTAssertFalse(source.contains("runModal()"))
        XCTAssertFalse(source.contains("apps.backup.return"))
    }

    func testFixedControlsAndSearchArePreservedAcrossSectionSwitching() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("TextField(SiloWellLocalization.text(\"apps.search\", locale: locale), text: $searchText)"))
        XCTAssertTrue(source.contains("ViewThatFits(in: .horizontal)"))
        XCTAssertTrue(source.contains("private var fixedControls: some View"))
        XCTAssertTrue(source.contains("backupButtons"))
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
        XCTAssertTrue(source.contains("loadErrorDescription(issue)"), "The issue popover reveals the concrete source error.")
        XCTAssertTrue(source.contains("loadErrorContext(issue)"), "Partial npm reads must explain the detected cause.")
        XCTAssertTrue(source.contains("inventory.retryNPM(locale: locale)"), "npm can be retried without scanning Homebrew again.")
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
        XCTAssertTrue(source.contains(".popover(isPresented: $issuesPresented"))
        XCTAssertTrue(source.contains("apps.issues.openDetails"))
        XCTAssertFalse(source.contains("issuesDisclosure"), "Expanding errors must not resize a list or its parent stack.")
        let macOS = try XCTUnwrap(source.range(of: "private var macOSContent:"))
        let packages = try XCTUnwrap(source.range(of: "private var packagesContent:", range: macOS.lowerBound..<source.endIndex))
        let indicator = try XCTUnwrap(source.range(of: "private var issuesIndicator:", range: packages.lowerBound..<source.endIndex))
        XCTAssertEqual(source[macOS.lowerBound..<packages.lowerBound].components(separatedBy: "ScrollView {").count - 1, 1)
        XCTAssertEqual(source[packages.lowerBound..<indicator.lowerBound].components(separatedBy: "ScrollView {").count - 1, 1)
        XCTAssertTrue(source.contains(".accessibilityHidden(navigation.section != .macOS)"))
        XCTAssertTrue(source.contains(".accessibilityHidden(navigation.section != .packages)"))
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
        XCTAssertTrue(source.contains("LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width)"))
    }

    func testMacRowsAreCompactAndExposeTechnicalDetailsAccessibly() throws {
        let source = try String(contentsOf:sources.appendingPathComponent("AppsView.swift"),encoding:.utf8)
        XCTAssertTrue(source.contains("AppsInventoryPresentation.displayPath(item.path, relativeTo: item.sourcePath)"))
        XCTAssertTrue(source.contains(#".help("\(item.displayName) · \(item.bundleIdentifier) · \(item.path)")"#))
        XCTAssertTrue(source.contains(#".accessibilityLabel("\(String(format: SiloWellLocalization.text("apps.row.number", locale: locale), ordinal)), \(item.displayName), v\(item.version), \(item.bundleIdentifier), \(item.path)")"#))
        XCTAssertTrue(source.contains("ScrollView {"))
    }

    func testAdaptiveGridAndCompactRowsUseWidthBasedColumnsAndInlineVersions() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("GeometryReader { geometry in"))
        XCTAssertTrue(source.contains("LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width)"))
        XCTAssertTrue(source.contains("Text(item.displayName)"))
        XCTAssertTrue(source.contains("Text(\"v\\(item.version)\")"))
        XCTAssertFalse(source.contains("Spacer(minLength: 0)\n            if item.kind == .macOSApplication"), "Versions must stay beside the row title, not at the far edge.")
    }

    func testPackageGroupsAndBackupPanelsUseStableIndependentLayout() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let comparison = try String(contentsOf: sources.appendingPathComponent("AppsBackupResultsView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width)"))
        XCTAssertTrue(comparison.contains("LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width)"))
        XCTAssertTrue(source.contains("panel.beginSheetModal(for: window, completionHandler: completion)"))
        XCTAssertFalse(source.contains("runModal()"), "A synchronous modal event loop can disrupt the SwiftUI split view and titlebar layout.")
        XCTAssertTrue(source.contains("private var fixedControls: some View"))
        XCTAssertTrue(source.contains(".popover(isPresented: $issuesPresented"))
    }

    func testComparisonSheetHasFixedHeaderAndExplicitCloseControl() throws {
        let comparison = try String(contentsOf: sources.appendingPathComponent("AppsBackupResultsView.swift"), encoding: .utf8)
        XCTAssertTrue(comparison.contains("fileName"))
        XCTAssertTrue(comparison.contains("apps.backup.readOnlyHint"))
        XCTAssertTrue(comparison.contains("apps.backup.closeComparison"))
        XCTAssertTrue(comparison.contains("comparisonCount(\"apps.backup.status.missing\""))
        XCTAssertTrue(comparison.contains("comparisonCount(\"apps.backup.status.review\""))
        XCTAssertTrue(comparison.contains("comparisonCount(\"apps.backup.status.installed\""))
        XCTAssertTrue(comparison.contains("@State private var installedExpanded = false"))
    }

    func testCaskSummaryAccountsForAppLinkedCasksWithoutDuplicatingRows() throws {
        let source = try String(contentsOf: sources.appendingPathComponent("AppsView.swift"), encoding: .utf8)
        let manager = try String(contentsOf: sources.appendingPathComponent("AppsPackageInventory.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("AppsCaskInventoryCounts.count(inventory.items)"))
        XCTAssertTrue(source.contains("apps.source.caskCount"))
        XCTAssertTrue(manager.contains("linkedIDs"))
        XCTAssertTrue(manager.contains("standaloneIDs.union(linkedIDs)"))
    }
}
