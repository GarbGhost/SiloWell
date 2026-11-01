import XCTest

final class NavigationLayoutRegressionTests: XCTestCase {
    private var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SiloWellApp", isDirectory: true)
    }

    func testNavigationSplitViewUsesOnlyItsSystemSidebarToggle() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)

        XCTAssertTrue(content.contains("NavigationSplitView(columnVisibility: $columnVisibility)"))
        XCTAssertTrue(content.contains("} detail: {"))
        XCTAssertFalse(content.contains("List(selection: $appState.selectedMainSection)"), "The three permanent sidebar destinations must not depend on a scrolling List offset.")
        XCTAssertTrue(content.contains("sidebarButton(.downloads"))
        XCTAssertTrue(content.contains("sidebarButton(.apps"))
        XCTAssertTrue(content.contains("sidebarButton(.appearance"))
        XCTAssertTrue(content.contains("VStack(alignment: .leading, spacing: 6)"))
        XCTAssertTrue(content.contains("main.sidebar.downloads"))
        XCTAssertTrue(content.contains("main.sidebar.apps"))
        XCTAssertTrue(content.contains("main.sidebar.appearance"))
        XCTAssertTrue(content.contains(".accessibilityIdentifier(\"main.sidebar\")"))
        XCTAssertFalse(content.contains("toolbar(removing: .sidebarToggle)"))
        XCTAssertFalse(content.contains("sidebarToggleButton"))
        XCTAssertFalse(content.contains("Image(systemName: \"sidebar.leading\")"))
        XCTAssertFalse(content.contains(".navigationTitle(\"SiloWell\")"), "The sidebar must not install a competing title into the system titlebar.")
        XCTAssertTrue(content.contains(".navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)"))
        XCTAssertTrue(content.contains(".navigationSplitViewStyle(.balanced)"))
        XCTAssertFalse(content.contains(".padding(.top, 112)"), "The layout must not compensate with fixed titlebar padding.")
    }

    func testSidebarSelectionLivesOutsideAppsComparisonNavigation() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)
        let split = try XCTUnwrap(content.range(of: "NavigationSplitView(columnVisibility: $columnVisibility)"))
        let detail = try XCTUnwrap(content.range(of: "} detail: {", range: split.lowerBound..<content.endIndex))
        XCTAssertTrue(content[detail.lowerBound...].contains("Group {"))
        XCTAssertFalse(content[detail.lowerBound...].contains("NavigationStack {"))
        XCTAssertEqual(content.components(separatedBy: "NavigationSplitView(columnVisibility: $columnVisibility)").count - 1, 1)
        XCTAssertFalse(content.contains("toolbar(removing: .sidebarToggle)"))
    }

    func testSharedTransparentWindowToolbarAndDownloadsKeepsOneVerticalScrollView() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)
        let downloads = try String(contentsOf: sourceRoot.appendingPathComponent("Features/Downloads/DownloadsView.swift"), encoding: .utf8)

        XCTAssertTrue(content.contains(".toolbarBackground(.hidden, for: .windowToolbar)"))
        XCTAssertFalse(content.contains(".toolbarBackground(.ultraThinMaterial, for: .windowToolbar)"))
        XCTAssertTrue(downloads.contains(".navigationTitle(\"Downloads\")"))
        XCTAssertTrue(downloads.contains("ScrollView {\n            LazyVStack"))
        let appDelegate = try String(contentsOf: sourceRoot.appendingPathComponent("SiloWellApp.swift"), encoding: .utf8)
        XCTAssertTrue(appDelegate.contains("window.styleMask.insert(.fullSizeContentView)"))
        XCTAssertTrue(appDelegate.contains("window.titlebarAppearsTransparent = true"))
        XCTAssertTrue(appDelegate.contains("window.toolbarStyle = .unified"))
    }
}
