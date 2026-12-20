import XCTest

final class NavigationLayoutRegressionTests: XCTestCase {
    private var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SiloWellApp", isDirectory: true)
    }

    func testRegularLaunchUsesTheFunctionalScreenshotDownloadsLayout() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)

        XCTAssertTrue(content.contains("private var usesScreenshotLayout: Bool {\n        appState.context?.isIsolatedTest == false || appState.isUIDesignPreview"))
        XCTAssertTrue(content.contains("if usesScreenshotLayout {\n                screenshotDesignContent\n            } else {\n                mainContent"))
        XCTAssertTrue(content.contains("DownloadsView(context: context, appState: appState, usesScreenshotLayout: true)"))
        XCTAssertTrue(content.contains(".frame(maxWidth: .infinity, maxHeight: .infinity)"))
        XCTAssertTrue(content.contains("screenshotNavigationButton(.homebrew, key: \"downloads.preview.nav.homebrew\""))
        XCTAssertTrue(content.contains("initialScope: .homebrew"))
        let russian = try String(contentsOf: sourceRoot.appendingPathComponent("Resources/ru.lproj/Localizable.strings"), encoding: .utf8)
        XCTAssertTrue(russian.contains("\"downloads.preview.nav.downloads\" = \"Сортировка файлов\""))
        XCTAssertTrue(russian.contains("\"downloads.preview.nav.apps\" = \"Приложения\""))
        XCTAssertTrue(russian.contains("\"downloads.preview.nav.homebrew\" = \"Пакеты Homebrew\""))
        XCTAssertFalse(content.contains("downloads.preview.nav.status"))
        XCTAssertFalse(content.contains("onOpenStatusPopover"))
    }

    func testScreenshotNavigationUsesEditorialIndicatorsAndAccessibleMotionAwareFeedback() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)

        XCTAssertTrue(content.contains("@Environment(\\.accessibilityReduceMotion) private var reduceMotion"))
        XCTAssertTrue(content.contains("Image(systemName: symbol)"))
        XCTAssertTrue(content.contains(".overlay(alignment: .bottom) {"))
        XCTAssertTrue(content.contains(".onHover { inside in"))
        XCTAssertTrue(content.contains("ScreenshotNavigationButtonStyle(tint: tint, isSelected: selected, isHovered: hovered, reduceMotion: reduceMotion)"))
        XCTAssertTrue(content.contains(".opacity(configuration.isPressed ? 0.72 : 1)"))
        XCTAssertTrue(content.contains("accessibilityAddTraits(selected ? .isSelected : [])"))
        XCTAssertTrue(content.contains("main.navigation.\\(identifier)"))
    }

    func testScreenshotHeaderKeepsNavigationSeparateAndDownloadsOwnsAutomaticSorting() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)
        let downloads = try String(contentsOf: sourceRoot.appendingPathComponent("Features/Downloads/DownloadsView.swift"), encoding: .utf8)

        XCTAssertTrue(content.contains("private var screenshotNavigation: some View {\n        HStack {"))
        XCTAssertTrue(content.contains(".padding(.horizontal, ScreenshotDesignPalette.contentHorizontalInset)"))
        XCTAssertTrue(content.contains("static let contentHorizontalInset: CGFloat = 25"))
        XCTAssertTrue(content.contains("screenshotNavigationItems"))
        XCTAssertTrue(content.contains("HStack(spacing: 4) {\n            screenshotNavigationButton(.downloads"))
        XCTAssertTrue(content.contains("Spacer(minLength: 12)\n            screenshotNavigationButton(.appearance"))
        XCTAssertFalse(content.contains("screenshotAutomaticSortingControl"))
        XCTAssertTrue(content.contains("main.navigation.group"))
        XCTAssertTrue(content.contains(".background(ScreenshotDesignPalette.header(colorScheme))"))
        XCTAssertFalse(content.contains("navigationPanelBorder(colorScheme)"))
        XCTAssertTrue(content.contains("SiloWellBranding.image(size: NSSize(width: 24, height: 24))"))
        XCTAssertTrue(downloads.contains("private var screenshotOverviewActions: some View"))
        XCTAssertTrue(downloads.contains("private var screenshotAutomaticSortingButton: some View"))
        XCTAssertTrue(downloads.contains("setAutomaticSorting(!isEnabled)"))
        XCTAssertTrue(downloads.contains("downloads.automation.toggle"))
        XCTAssertTrue(downloads.contains("DownloadsPrimaryActionButtonStyle"))
        XCTAssertTrue(downloads.contains("downloads.editorial.automaticSorting"))
        XCTAssertTrue(downloads.contains("downloads.editorial.destinations"))
        XCTAssertTrue(downloads.contains("CoralPaperTexture"))
        XCTAssertTrue(downloads.contains("EditorialAnimatedFolderIcon") || content.contains("EditorialAnimatedFolderIcon"))
        XCTAssertTrue(downloads.contains("guard context.isIsolatedTest else { return \"~/Downloads\" }"))
    }

    func testSettingsKeepLanguageChoiceAndFollowSystemAppearance() throws {
        let settings = try String(contentsOf: sourceRoot.appendingPathComponent("AppearanceSettingsView.swift"), encoding: .utf8)
        let app = try String(contentsOf: sourceRoot.appendingPathComponent("SiloWellApp.swift"), encoding: .utf8)

        XCTAssertTrue(settings.contains("InterfaceLanguage.selectableLanguages"))
        XCTAssertFalse(settings.contains("settings.palette"))
        XCTAssertFalse(settings.contains("settings.appearanceMode"))
        XCTAssertFalse(settings.contains("settings.menuBackground"))
        XCTAssertFalse(settings.contains("settings.menuMaterial"))
        XCTAssertFalse(app.contains(".preferredColorScheme("))
        XCTAssertTrue(app.contains(".fill(.regularMaterial)"))
    }

    func testScreenshotAppsRouteKeepsInventoryAndBackupActionsInTheContent() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)
        let apps = try String(contentsOf: sourceRoot.appendingPathComponent("Features/Apps/AppsView.swift"), encoding: .utf8)

        XCTAssertTrue(content.contains("isAppsSyntheticReview: inventory.isAppsSyntheticReview,\n                                     usesScreenshotLayout: true,\n                                     initialScope: .applications"))
        XCTAssertTrue(apps.contains("screenshotInventoryHeader"))
        XCTAssertTrue(apps.contains("screenshotLibraryControls"))
        XCTAssertTrue(apps.contains("if isAppsSyntheticReview && !usesScreenshotLayout { syntheticReviewBanner }"))
        XCTAssertTrue(apps.contains("displayMode = .grid"))
        XCTAssertTrue(apps.contains("backupButton(\"apps.backup.export\""))
        XCTAssertTrue(apps.contains("backupButton(\"apps.backup.import\", symbol: \"square.and.arrow.down\", action: importBackup)"))
        XCTAssertTrue(apps.contains("inventory.refresh(locale: locale)"))
        XCTAssertTrue(apps.contains("if libraryScope == .overview || libraryScope == .formulae || libraryScope == .homebrew"))
        XCTAssertTrue(apps.contains("if libraryScope == .overview || libraryScope == .casks || libraryScope == .homebrew"))
    }

    func testNavigationSplitViewUsesOnlyItsSystemSidebarToggle() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)

        XCTAssertTrue(content.contains("NavigationSplitView(columnVisibility: $columnVisibility)"))
        XCTAssertTrue(content.contains("} detail: {"))
        XCTAssertFalse(content.contains("List(selection: $appState.selectedMainSection)"), "Permanent sidebar destinations must not depend on a scrolling List offset.")
        XCTAssertTrue(content.contains("sidebarButton(.downloads"))
        XCTAssertTrue(content.contains("sidebarButton(.apps"))
        XCTAssertTrue(content.contains("sidebarButton(.homebrew"))
        XCTAssertTrue(content.contains("sidebarButton(.appearance"))
        XCTAssertTrue(content.contains("VStack(alignment: .leading, spacing: 6)"))
        XCTAssertTrue(content.contains("main.sidebar.downloads"))
        XCTAssertTrue(content.contains("main.sidebar.apps"))
        XCTAssertTrue(content.contains("main.sidebar.homebrew"))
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

    func testSharedWindowUsesFixedSizeAndDownloadsKeepsOneVerticalScrollView() throws {
        let content = try String(contentsOf: sourceRoot.appendingPathComponent("ContentView.swift"), encoding: .utf8)
        let downloads = try String(contentsOf: sourceRoot.appendingPathComponent("Features/Downloads/DownloadsView.swift"), encoding: .utf8)

        XCTAssertTrue(content.contains("MainWindowWindowConfigurator()"))
        XCTAssertTrue(content.contains("EditorialApplicationShell"))
        XCTAssertTrue(downloads.contains("ScrollView {"))
        XCTAssertTrue(downloads.contains("LazyVStack"))
        let appDelegate = try String(contentsOf: sourceRoot.appendingPathComponent("SiloWellApp.swift"), encoding: .utf8)
        XCTAssertTrue(appDelegate.contains("window.styleMask.insert(.fullSizeContentView)"))
        XCTAssertTrue(appDelegate.contains("window.titlebarAppearsTransparent = true"))
        XCTAssertTrue(appDelegate.contains("window.toolbarStyle = .unified"))
        XCTAssertTrue(appDelegate.contains("window.contentMinSize = contentSize"))
        XCTAssertTrue(appDelegate.contains("window.contentMaxSize = contentSize"))
        XCTAssertTrue(content.contains(".ignoresSafeArea()"))
    }
}
