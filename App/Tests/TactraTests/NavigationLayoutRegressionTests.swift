import XCTest

final class NavigationLayoutRegressionTests: XCTestCase {
    private var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/TactraApp", isDirectory: true)
    }

    func testNavigationSplitViewUsesOnlyItsSystemSidebarToggle() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)

        XCTAssertTrue(content.contains("NavigationSplitView(columnVisibility: $columnVisibility)"))
        XCTAssertFalse(content.contains("toolbar(removing: .sidebarToggle)"))
        XCTAssertFalse(content.contains("sidebarToggleButton"))
        XCTAssertFalse(content.contains("Image(systemName: \"sidebar.leading\")"))
        XCTAssertFalse(content.contains(".navigationTitle(\"SiloWell\")"), "The sidebar must not install a competing title into the system titlebar.")
    }

    func testWindowToolbarIsVisibleAndDownloadsKeepsOneVerticalScrollView() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)
        let downloads = try String(contentsOf: sourceRoot.appendingPathComponent("Features/Downloads/DownloadsView.swift"), encoding: .utf8)

        XCTAssertTrue(content.contains(".toolbarBackground(.visible, for: .windowToolbar)"))
        XCTAssertFalse(content.contains(".toolbarBackground(.ultraThinMaterial, for: .windowToolbar)"))
        XCTAssertTrue(downloads.contains(".navigationTitle(\"Downloads\")"))
        XCTAssertTrue(downloads.contains("ScrollView {\n            LazyVStack"))
    }
}
