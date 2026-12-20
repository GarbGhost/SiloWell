import Foundation
import CryptoKit
import XCTest
@testable import SiloWellApp

final class DownloadsRuntimeContextTests: XCTestCase {
    @MainActor
    func testExplicitTestModeRoutesEveryEnginePathIntoOneSandbox() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "runtime-context")
        let context = try DownloadsRuntimeContext.isolatedTest(projectRoot: project)

        XCTAssertTrue(context.isIsolatedTest)
        XCTAssertEqual(context.downloadsDirectory.path, project.appendingPathComponent("Tests/DownloadsSandbox/Downloads").path)
        XCTAssertEqual(context.dataDirectory.path, project.appendingPathComponent("Tests/DownloadsSandbox/Data").path)
        XCTAssertEqual(context.temporaryDirectory.path, project.appendingPathComponent("Tests/DownloadsSandbox/Temp").path)

        let client = SortEngineClient(context: context)
        XCTAssertTrue(client.routes(to: context))
        for arguments in [["--preview"], ["--apply"], ["--history"], ["--undo"], ["--undo", "fixture-id"], ["--independent-toggle", "fixture-id", "name"], ["--file", "fixture.pdf", "--expected-file-id", "1:2"]] {
            let process = client.makeProcess(arguments: arguments)
            XCTAssertEqual(process.arguments?.suffix(from: 2).first, context.sorterScript.path)
            XCTAssertEqual(process.environment?["SMART_DOWNLOADS_DOWNLOADS"], context.downloadsDirectory.path)
            XCTAssertEqual(process.environment?["SMART_DOWNLOADS_DATA"], context.dataDirectory.path)
            XCTAssertEqual(process.environment?["SMART_DOWNLOADS_PROJECT_ROOT"], context.projectRoot.path)
            XCTAssertEqual(process.environment?["TMPDIR"], context.temporaryDirectory.path)
            XCTAssertEqual(process.environment?["PYTHONDONTWRITEBYTECODE"], "1")
        }

        let listed = DownloadsDirectory().items(in: context.downloadsDirectory)
        XCTAssertTrue(listed.isEmpty)
        XCTAssertTrue(context.validate(context.downloadsDirectory))
        XCTAssertTrue(context.validate(context.dataDirectory))
        XCTAssertTrue(context.validate(context.temporaryDirectory))
        XCTAssertFalse(context.validate(project.appendingPathComponent("Downloads")))
        XCTAssertFalse(context.validate(context.downloadsDirectory.appendingPathComponent("../Data")))
        let watcher = SandboxWatcher(
            downloadsDirectory: context.downloadsDirectory,
            sorterScript: context.sorterScript,
            dataDirectory: context.dataDirectory,
            preferences: InMemoryDownloadsPreferenceStore()
        )
        XCTAssertTrue(watcher.isConfigured(for: context))
    }

    func testBundledEngineLocatorRequiresTheRuntimeModules() throws {
        let resources = try TestFixtureSupport.makeDirectory(for: self, prefix: "bundled-engine")
        let engine = resources.appendingPathComponent("Engine", isDirectory: true)
        try FileManager.default.createDirectory(at: engine, withIntermediateDirectories: true)
        let sorter = engine.appendingPathComponent("sort.py")
        try Data().write(to: sorter)
        XCTAssertNil(DownloadsRuntimeContext.bundledSorter(in: resources))

        for name in ["rename_journal.py", "safe_rename.py", "independent_history.py", "operation_lock.py", "metadata_reader.py", "download_origin.py", "filename_analyzer.py", "name_generator.py", "rename_policy.py"] {
            try Data().write(to: engine.appendingPathComponent(name))
        }
        XCTAssertEqual(DownloadsRuntimeContext.bundledSorter(in: resources), sorter)
    }

    func testIsolatedXcodeRunFallsBackToCompleteSourceTreeEngine() throws {
        let home = try TestFixtureSupport.makeDirectory(for: self, prefix: "xcode-engine-fallback")
        let project = home.appendingPathComponent("Developer/SiloWell", isDirectory: true)
        let engine = project.appendingPathComponent("Engine", isDirectory: true)
        let resources = home.appendingPathComponent("XcodeResources", isDirectory: true)
        try FileManager.default.createDirectory(at: engine, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        for name in ["sort.py", "rename_journal.py", "safe_rename.py", "independent_history.py", "operation_lock.py",
                     "metadata_reader.py", "download_origin.py", "filename_analyzer.py", "name_generator.py", "rename_policy.py"] {
            try Data().write(to: engine.appendingPathComponent(name))
        }
        let configuration = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", DownloadsRuntimeContext.testModeArgument],
            // Metadata-only URL outside DownloadsSandbox, matching an Xcode executable.
            // All resources and writable paths still belong to the synthetic home.
            bundleURL: URL(fileURLWithPath: "/SyntheticXcode/DerivedData/Build/Products/Debug"),
            info: [:],
            homeDirectory: home
        )

        let context = try DownloadsRuntimeContext.launch(configuration: configuration, resourcesDirectory: resources)

        XCTAssertTrue(context.isIsolatedTest)
        XCTAssertFalse(configuration.isReviewBuild)
        XCTAssertEqual(context.projectRoot, project.standardizedFileURL)
        XCTAssertEqual(context.sorterScript, engine.appendingPathComponent("sort.py"))
        XCTAssertEqual(context.downloadsDirectory, project.appendingPathComponent("Tests/DownloadsSandbox/Downloads"))
    }

    func testSourceTreeEngineFallbackRejectsSymlinkedEngineDirectory() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "xcode-engine-symlink")
        let project = root.appendingPathComponent("Developer/SiloWell", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("EngineTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for name in ["sort.py", "rename_journal.py", "safe_rename.py", "independent_history.py", "operation_lock.py",
                     "metadata_reader.py", "download_origin.py", "filename_analyzer.py", "name_generator.py", "rename_policy.py"] {
            try Data().write(to: target.appendingPathComponent(name))
        }
        try FileManager.default.createSymbolicLink(
            at: project.appendingPathComponent("Engine", isDirectory: true),
            withDestinationURL: target
        )

        XCTAssertNil(DownloadsRuntimeContext.sourceTreeSorter(in: project))
    }

    func testRegularLaunchNeverUsesSourceTreeEngineFallback() throws {
        let home = try TestFixtureSupport.makeDirectory(for: self, prefix: "regular-no-source-engine-fallback")
        let project = home.appendingPathComponent("Developer/SiloWell", isDirectory: true)
        let engine = project.appendingPathComponent("Engine", isDirectory: true)
        let resources = home.appendingPathComponent("EmptyAppResources", isDirectory: true)
        try FileManager.default.createDirectory(at: engine, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        for name in ["sort.py", "rename_journal.py", "safe_rename.py", "independent_history.py", "operation_lock.py",
                     "metadata_reader.py", "download_origin.py", "filename_analyzer.py", "name_generator.py", "rename_policy.py"] {
            try Data().write(to: engine.appendingPathComponent(name))
        }
        let configuration = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell"],
            // Do not let the fixture's sandbox ancestor implicitly select test mode.
            bundleURL: URL(fileURLWithPath: "/SyntheticLaunchHome/Applications/SiloWell.app"),
            info: [:],
            homeDirectory: home
        )

        XCTAssertFalse(configuration.isIsolatedTest)
        XCTAssertThrowsError(try DownloadsRuntimeContext.launch(
            configuration: configuration,
            resourcesDirectory: resources,
            regularDataDirectory: home.appendingPathComponent("ApplicationSupport/SiloWell")
        )) { error in
            XCTAssertEqual(error.localizedDescription, DownloadsRuntimeContext.ContextError.engineUnavailable.localizedDescription)
        }
    }

    func testInstallableReviewAppIdentityAndResources() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        guard let selectedApp = ProcessInfo.processInfo.environment["SILOWELL_RELEASE_APP"] else {
            throw XCTSkip("No isolated SiloWell review candidate was selected.")
        }
        let appURL = URL(fileURLWithPath: selectedApp).standardizedFileURL
        let sandbox = project.appendingPathComponent("Tests/DownloadsSandbox", isDirectory: true).standardizedFileURL
        guard appURL.path.hasPrefix(sandbox.path + "/") else {
            throw XCTSkip("The selected review candidate is outside Tests/DownloadsSandbox.")
        }
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            XCTFail("The selected SiloWell review candidate does not exist: \(appURL.path)")
            return
        }
        let bundle = try XCTUnwrap(Bundle(url: appURL))

        XCTAssertEqual(bundle.bundleIdentifier, "com.silowell.app")
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "SiloWell")
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String, "com.silowell.app")
        XCTAssertEqual(
            bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            ProcessInfo.processInfo.environment["SILOWELL_EXPECTED_VERSION"]
        )
        XCTAssertEqual(
            bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
            ProcessInfo.processInfo.environment["SILOWELL_EXPECTED_BUILD"]
        )

        let resources = try XCTUnwrap(bundle.resourceURL)
        XCTAssertEqual(
            DownloadsRuntimeContext.bundledSorter(in: resources)?.path,
            resources.appendingPathComponent("Engine/sort.py").path
        )
        let categoryBundleName = "SiloWell_SiloWellApp.bundle"
        XCTAssertTrue(FileManager.default.fileExists(atPath: resources.appendingPathComponent(categoryBundleName).path))
        let categoriesURL = resources.appendingPathComponent(
            "\(categoryBundleName)/Contents/Resources/managed_categories.json"
        )
        let categories = try JSONDecoder().decode([String].self, from: Data(contentsOf: categoriesURL))
        XCTAssertEqual(categories.count, 9)
        XCTAssertEqual(categories.last, "Остальное")
    }

    @MainActor
    func testTestModeStateNeverReadsOrChangesLivePreferences() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .standardizedFileURL
        let context = try DownloadsRuntimeContext.isolatedTest(projectRoot: project)
        let livePreferences = AuditedDownloadsPreferenceStore()
        livePreferences.set(["kept"], forKey: "tactra.sandbox.restoredFileIdentifiers")
        livePreferences.resetAccessCounts()
        let selectedLivePreferences = DownloadsWatcherLifecycle.livePreferenceStore(
            context: context,
            regularStore: livePreferences
        )
        let liveWatcher = SandboxWatcher(
            downloadsDirectory: project.appendingPathComponent("Tests/DownloadsSandbox/Temp/live/Downloads"),
            sorterScript: context.sorterScript,
            dataDirectory: project.appendingPathComponent("Tests/DownloadsSandbox/Temp/live/Data"),
            realDownloadsMode: true,
            preferences: selectedLivePreferences
        )
        liveWatcher.automaticSortingEnabled = true
        XCTAssertEqual(livePreferences.readCount, 0, "Test-mode initialization must not read ordinary preferences")
        XCTAssertEqual(livePreferences.writeCount, 0, "Test-mode initialization must not modify ordinary preferences")
        let appState = DownloadsApplicationState(context: context)
        XCTAssertTrue(appState.activeWatcher === appState.sandboxWatcher)
        XCTAssertTrue(appState.activeWatcher === appState.liveDownloadsWatcher)
        XCTAssertEqual(appState.statusText, "Выключено · тестовая песочница")
        XCTAssertEqual(appState.menuStatus, .disabled)
        appState.setAutomaticSorting(true)
        XCTAssertTrue(appState.activeWatcher?.isMonitoring == true,
                      "The shared test watcher should monitor only the isolated Downloads folder")
        XCTAssertEqual(appState.menuStatus, .waiting)
        appState.mainWindowDidClose()
        XCTAssertTrue(appState.activeWatcher?.automaticSortingEnabled == true,
                      "Closing the main window must preserve the shared watcher state")
        XCTAssertTrue(appState.activeWatcher?.isMonitoring == true,
                      "Closing the main window must leave the watcher running")
        XCTAssertEqual(livePreferences.readCount, 0, "Test mode must not read live preferences")
        XCTAssertEqual(livePreferences.writeCount, 0, "Test mode must not write live preferences")
        XCTAssertEqual(
            livePreferences.stringArray(forKey: "tactra.sandbox.restoredFileIdentifiers"),
            ["kept"],
            "The ordinary preference fixture must remain unchanged"
        )
        appState.stopForApplicationTermination()
        XCTAssertFalse(appState.activeWatcher?.automaticSortingEnabled ?? true,
                       "Full application termination must disable the watcher")
        XCTAssertEqual(appState.menuStatus, .disabled)
        liveWatcher.stop()
    }

    @MainActor
    func testMenuStatusReportsUnavailableContextAsAnError() {
        let appState = DownloadsApplicationState(context: nil)

        XCTAssertEqual(appState.menuStatus, .unavailable)
        XCTAssertTrue(appState.menuStatus.isError)
    }

    @MainActor
    func testAppsInventoryModelRemainsStableWhenMainSectionChanges() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .standardizedFileURL
        let sandbox = project.appendingPathComponent("Tests/DownloadsSandbox", isDirectory: true)
        let context = DownloadsRuntimeContext(
            mode: .isolatedTest,
            projectRoot: project,
            downloadsDirectory: sandbox.appendingPathComponent("Downloads", isDirectory: true),
            dataDirectory: sandbox.appendingPathComponent("Data", isDirectory: true),
            temporaryDirectory: sandbox.appendingPathComponent("Temp", isDirectory: true),
            sorterScript: project.appendingPathComponent("Engine/sort.py")
        )
        let appState = DownloadsApplicationState(context: context)
        let inventory = try XCTUnwrap(appState.appsInventory)

        appState.selectedMainSection = .apps
        appState.selectedMainSection = .downloads
        appState.selectedMainSection = .apps

        XCTAssertTrue(appState.appsInventory === inventory)
        XCTAssertEqual(appState.selectedMainSection, .apps)
        XCTAssertEqual(AppsInventoryRoots.locations(isTestMode: true, sandboxRoot: context.sandboxRoot),
                       [context.sandboxRoot.appendingPathComponent("AppsInventoryReview/Fixtures", isDirectory: true)])
    }

    @MainActor
    func testEnabledButStoppedWatcherIsReportedAsFailure() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .standardizedFileURL
        let context = try DownloadsRuntimeContext.isolatedTest(projectRoot: project)
        let appState = DownloadsApplicationState(context: context)
        let watcher = try XCTUnwrap(appState.activeWatcher)

        watcher.automaticSortingEnabled = true
        watcher.stop()

        XCTAssertFalse(watcher.isMonitoring)
        XCTAssertEqual(appState.menuStatus, .failed)
    }

    @MainActor
    func testSettingsRouteSelectsAppearanceSection() {
        let appState = DownloadsApplicationState(context: nil)

        appState.showAppearanceSettings()

        XCTAssertEqual(appState.selectedMainSection, .appearance)
    }

    @MainActor
    func testMenuAppearanceRouteStaysInsideCompactMenuAndReturnsHome() {
        let appState = DownloadsApplicationState(context: nil)
        let mainSection = appState.selectedMainSection

        appState.showMenuAppearanceSettings()

        XCTAssertEqual(appState.menuScreen, .appearance)
        XCTAssertEqual(appState.selectedMainSection, mainSection,
                       "Opening menu appearance settings must not route or open the main window")

        appState.showMenuHome()

        XCTAssertEqual(appState.menuScreen, .home)
        XCTAssertEqual(appState.selectedMainSection, mainSection)
    }

    @MainActor
    func testRegularModeTestPreferenceSelectionStillUsesProvidedStore() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "regular-lifecycle")
        let context = DownloadsRuntimeContext.regular(
            projectRoot: fixture,
            downloadsDirectory: fixture.appendingPathComponent("Downloads"),
            dataDirectory: fixture.appendingPathComponent("Data")
        )
        let livePreferences = AuditedDownloadsPreferenceStore()
        let selectedLivePreferences = DownloadsWatcherLifecycle.livePreferenceStore(
            context: context,
            regularStore: livePreferences
        )
        let liveWatcher = SandboxWatcher(
            downloadsDirectory: fixture.appendingPathComponent("LiveDownloads"),
            sorterScript: context.sorterScript,
            dataDirectory: fixture.appendingPathComponent("LiveData"),
            realDownloadsMode: true,
            preferences: selectedLivePreferences
        )
        XCTAssertEqual(livePreferences.readCount, 1, "Regular mode must retain its existing preference-store loading")
        liveWatcher.automaticSortingEnabled = true
        livePreferences.resetAccessCounts()
        XCTAssertFalse(liveWatcher.isMonitoring)
        XCTAssertEqual(livePreferences.writeCount, 0, "Disabling real mode must not persist through a test store")
    }

    func testTestModeRejectsTraversalPath() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "runtime-traversal")
        let traversingProject = URL(fileURLWithPath: project.path + "/../outside", isDirectory: true)
        XCTAssertThrowsError(try DownloadsRuntimeContext.isolatedTest(projectRoot: traversingProject))
    }

    func testTestModeRejectsSymbolicLinkInSandboxPath() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "runtime-symlink")
        let sandboxContents = project.appendingPathComponent("redirect", isDirectory: true)
        try FileManager.default.createDirectory(at: sandboxContents, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            at: project.appendingPathComponent("Tests", isDirectory: true),
            withDestinationURL: sandboxContents
        )
        XCTAssertThrowsError(try DownloadsRuntimeContext.isolatedTest(projectRoot: project))
    }

    func testRegularModeRemainsOptInWithSyntheticRoots() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "regular-mode-routing")
        let downloads = project.appendingPathComponent("Regular/Downloads", isDirectory: true)
        let data = project.appendingPathComponent("Regular/Data", isDirectory: true)
        let temporary = project.appendingPathComponent("Regular/Temp", isDirectory: true)
        let context = DownloadsRuntimeContext.regular(
            projectRoot: project,
            sorterScript: project.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: data,
            temporaryDirectory: temporary
        )
        let client = SortEngineClient(context: context)

        XCTAssertFalse(context.isIsolatedTest)
        XCTAssertEqual(context.downloadsDirectory.standardizedFileURL, downloads.standardizedFileURL)
        XCTAssertEqual(context.dataDirectory.standardizedFileURL, data.standardizedFileURL)
        XCTAssertNil(client.baseEnvironment["SMART_DOWNLOADS_TEST_MODE"])
        XCTAssertEqual(
            client.baseEnvironment["TMPDIR"],
            ProcessInfo.processInfo.environment["TMPDIR"]
        )
        XCTAssertEqual(client.makeProcess(arguments: ["--preview"]).environment?["SMART_DOWNLOADS_DOWNLOADS"], downloads.path)
        XCTAssertEqual(client.makeProcess(arguments: ["--preview"]).environment?["SMART_DOWNLOADS_DATA"], data.path)
    }

    @MainActor
    func testAutomaticSortRoutingKeepsRegularAndTestModesOnSyntheticRoots() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "automatic-sort-routing")
        let script = fixture.appendingPathComponent("Engine/sort.py")
        let regularDownloads = fixture.appendingPathComponent("Regular/Downloads", isDirectory: true)
        let regularData = fixture.appendingPathComponent("Regular/Data", isDirectory: true)
        let regular = DownloadsRuntimeContext.regular(
            projectRoot: fixture,
            sorterScript: script,
            downloadsDirectory: regularDownloads,
            dataDirectory: regularData,
            temporaryDirectory: fixture.appendingPathComponent("Regular/Temp", isDirectory: true)
        )
        let regularWatcher = SandboxWatcher(
            downloadsDirectory: regularDownloads,
            sorterScript: script,
            dataDirectory: regularData,
            realDownloadsMode: true,
            preferences: InMemoryDownloadsPreferenceStore()
        )
        XCTAssertFalse(regularWatcher.automaticSortingEnabled)
        let regularClient = try XCTUnwrap(SortEngineClient.automaticSortClient(
            context: regular,
            downloadsDirectory: regularDownloads,
            dataDirectory: regularData,
            sorterScript: script
        ))

        XCTAssertTrue(regularClient.routes(to: regular))
        XCTAssertEqual(regularClient.makeProcess(arguments: ["--file", "new.pdf"]).environment?["SMART_DOWNLOADS_DOWNLOADS"], regularDownloads.path)
        XCTAssertEqual(regularClient.makeProcess(arguments: ["--file", "new.pdf"]).environment?["SMART_DOWNLOADS_DATA"], regularData.path)
        XCTAssertNil(regularClient.baseEnvironment["SMART_DOWNLOADS_TEST_MODE"])
        XCTAssertNil(SortEngineClient.automaticSortClient(
            context: regular,
            downloadsDirectory: regularDownloads,
            dataDirectory: regularData,
            sorterScript: fixture.appendingPathComponent("other-sort.py")
        ))

        let isolated = try DownloadsRuntimeContext.isolatedTest(projectRoot: fixture)
        let isolatedClient = try XCTUnwrap(SortEngineClient.automaticSortClient(
            context: isolated,
            downloadsDirectory: isolated.downloadsDirectory,
            dataDirectory: isolated.dataDirectory,
            sorterScript: isolated.sorterScript
        ))
        XCTAssertTrue(isolatedClient.routes(to: isolated))
        XCTAssertEqual(isolatedClient.makeProcess(arguments: ["--file", "fixture.pdf"]).environment?["SMART_DOWNLOADS_DOWNLOADS"], isolated.downloadsDirectory.path)
        XCTAssertEqual(isolatedClient.baseEnvironment["TMPDIR"], isolated.temporaryDirectory.path)
        XCTAssertEqual(isolatedClient.baseEnvironment["SMART_DOWNLOADS_TEST_MODE"], "1")
        XCTAssertEqual(isolatedClient.baseEnvironment["SMART_DOWNLOADS_SANDBOX_ROOT"], isolated.sandboxRoot.path)
        XCTAssertNil(SortEngineClient.automaticSortClient(
            context: isolated,
            downloadsDirectory: regularDownloads,
            dataDirectory: regularData,
            sorterScript: isolated.sorterScript
        ))
    }

    func testPackagedBundleEngineReadsSyntheticHistoryWithoutRuntimeEngineCopy() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "packaged-history")
        let bundleResources = project.appendingPathComponent("Simulated/SiloWell.app/Contents/Resources", isDirectory: true)
        let bundledEngine = bundleResources.appendingPathComponent("Engine", isDirectory: true)
        try FileManager.default.createDirectory(at: bundledEngine, withIntermediateDirectories: true)
        let sourceEngine = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Engine", isDirectory: true)
        for source in try FileManager.default.contentsOfDirectory(at: sourceEngine, includingPropertiesForKeys: nil)
            where source.pathExtension == "py" {
            try FileManager.default.copyItem(at: source, to: bundledEngine.appendingPathComponent(source.lastPathComponent))
        }
        let categoryResource = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App/Sources/SiloWellApp/Resources/managed_categories.json")
        let resourceBundle = bundleResources.appendingPathComponent(
            "SiloWell_SiloWellApp.bundle/Contents/Resources", isDirectory: true
        )
        try FileManager.default.createDirectory(at: resourceBundle, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: categoryResource,
            to: resourceBundle.appendingPathComponent("managed_categories.json")
        )

        let runtime = project.appendingPathComponent("SyntheticData/SiloWell/DownloadsAutomation/Runtime", isDirectory: true)
        let downloads = project.appendingPathComponent("SyntheticData/Downloads", isDirectory: true)
        let data = project.appendingPathComponent("SyntheticData/SiloWell/DownloadsAutomation", isDirectory: true)
        let temporary = project.appendingPathComponent("SyntheticData/Temp", isDirectory: true)
        for directory in [runtime, downloads, data, temporary] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let payload = Data("synthetic history file".utf8)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let operationID = "0123456789abcdef0123456789abcdef"
        let stamp = "2026-10-27T12:00:00+00:00"
        let rows: [[String: Any]] = [
            ["id": operationID, "timestamp": stamp, "event": "planned", "old_name": "fixture.txt", "new_name": "fixture.txt", "category": "Документы", "sha256": digest],
            ["id": operationID, "timestamp": stamp, "event": "applied", "old_name": "fixture.txt", "new_name": "fixture.txt", "category": "Документы", "sha256": digest]
        ]
        let journal = rows.map { row in
            let bytes = try! JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            return String(decoding: bytes, as: UTF8.self)
        }.joined(separator: "\n") + "\n"
        try Data(journal.utf8).write(to: data.appendingPathComponent("sort_history.jsonl"))

        let context = DownloadsRuntimeContext.regular(
            projectRoot: runtime,
            bundleResourcesDirectory: bundleResources,
            downloadsDirectory: downloads,
            dataDirectory: data,
            temporaryDirectory: temporary
        )
        XCTAssertEqual(context.sorterScript, bundleResources.appendingPathComponent("Engine/sort.py"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: runtime.appendingPathComponent("Engine/sort.py").path))
        let client = SortEngineClient(context: context, pythonCommand: PythonRuntimeResolver.command)
        let process = client.makeProcess(arguments: ["--history"])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let response = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: response, as: UTF8.self))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
        let operations = try XCTUnwrap(json["operations"] as? [[String: Any]])
        XCTAssertEqual(operations.count, 1)
        XCTAssertEqual(operations.first?["id"] as? String, operationID)
        XCTAssertEqual(operations.first?["category"] as? String, "Документы")
        XCTAssertEqual(data.path, process.environment?["SMART_DOWNLOADS_DATA"])
        XCTAssertTrue(context.sorterScript.path.contains("/Contents/Resources/Engine/"))
    }
}

private final class AuditedDownloadsPreferenceStore: DownloadsPreferenceStore {
    private var values: [String: Any] = [:]
    private(set) var readCount = 0
    private(set) var writeCount = 0

    func set(_ value: Any?, forKey defaultName: String) {
        writeCount += 1
        values[defaultName] = value
    }

    func stringArray(forKey defaultName: String) -> [String]? {
        readCount += 1
        return values[defaultName] as? [String]
    }

    func resetAccessCounts() {
        readCount = 0
        writeCount = 0
    }
}
