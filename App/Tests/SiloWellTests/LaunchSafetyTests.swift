import Foundation
import XCTest
@testable import SiloWellApp

final class LaunchSafetyTests: XCTestCase {
    func testReviewBundleWithoutArgumentsCannotSelectRealMode() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-project")
        let bundle = project.appendingPathComponent("Tests/DownloadsSandbox/Review/SiloWell.app")
        let metadata: [[String: Any]] = [[:], [SiloWellLaunchConfiguration.reviewKey: true]]
        for info in metadata {
            let config = try SiloWellLaunchConfiguration.resolve(arguments: ["SiloWell"], bundleURL: bundle, info: info)
            XCTAssertTrue(config.isIsolatedTest)
            XCTAssertTrue(config.isReviewBuild)
            XCTAssertEqual(config.projectRoot.path, project.path)
        }
    }

    func testExplicitArgumentUsesIsolatedModeAndRegularPolicyStaysRegular() throws {
        let home = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-home")
        let bundle = URL(fileURLWithPath: "/SyntheticLaunchHome/Applications/SiloWell.app")
        let test = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", "--downloads-test-mode"], bundleURL: bundle, info: [:], homeDirectory: home)
        XCTAssertTrue(test.isIsolatedTest)
        XCTAssertEqual(test.projectRoot.path, home.appendingPathComponent("Developer/SiloWell").path)
        let regular = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell"], bundleURL: bundle, info: [:], homeDirectory: home)
        XCTAssertFalse(regular.isIsolatedTest)
        XCTAssertFalse(regular.isReviewBuild)
    }

    func testMarkedReviewOutsideSandboxAndMalformedFlagFailClosed() throws {
        let bundle = URL(fileURLWithPath: "/SyntheticLaunchHome/Applications/SiloWell.app")
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell"], bundleURL: bundle, info: [SiloWellLaunchConfiguration.reviewKey: true]))
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", "--downloads-test-mode=false"], bundleURL: bundle, info: [:]))
    }

    func testUIDesignPreviewIsAvailableOnlyInMarkedSandboxReviewBuild() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-ui-preview")
        let bundle = project.appendingPathComponent("Tests/DownloadsSandbox/UIDesign/SiloWell.app")
        let configuration = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", "--downloads-test-mode", SiloWellLaunchConfiguration.uiDesignPreviewArgument],
            bundleURL: bundle,
            info: [SiloWellLaunchConfiguration.reviewKey: true]
        )
        XCTAssertTrue(configuration.isUIDesignPreview)
        XCTAssertTrue(configuration.isIsolatedTest)
        XCTAssertTrue(configuration.isReviewBuild)
        XCTAssertEqual(configuration.projectRoot.path, project.path)

        let realAppsConfiguration = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.realAppsInventoryReviewArgument,
                        SiloWellLaunchConfiguration.uiDesignPreviewArgument],
            bundleURL: bundle,
            info: [SiloWellLaunchConfiguration.reviewKey: true]
        )
        XCTAssertTrue(realAppsConfiguration.isUIDesignPreview)
        XCTAssertTrue(realAppsConfiguration.isAppsRealInventoryReview)
        XCTAssertTrue(realAppsConfiguration.isIsolatedTest)
        XCTAssertEqual(realAppsConfiguration.projectRoot.path, project.path)

        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.uiDesignPreviewArgument],
            bundleURL: bundle,
            info: [SiloWellLaunchConfiguration.reviewKey: true]
        ))
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.uiDesignPreviewArgument],
            bundleURL: URL(fileURLWithPath: "/Applications/SiloWell.app"),
            info: [:]
        ))
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", "--ui-design-preview=true"],
            bundleURL: bundle,
            info: [SiloWellLaunchConfiguration.reviewKey: true]
        ))
    }

    func testUIDesignPreviewCanRunFromXcodeDebugOnlyWithExplicitTestIsolation() throws {
        let home = try TestFixtureSupport.makeDirectory(for: self, prefix: "xcode-ui-preview-home")
        let xcodeExecutable = URL(fileURLWithPath: "/SyntheticXcode/DerivedData/App/Build/Products/Debug/SiloWell")
        let configuration = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", "--downloads-test-mode", SiloWellLaunchConfiguration.uiDesignPreviewArgument],
            bundleURL: xcodeExecutable,
            info: [:],
            homeDirectory: home
        )

        XCTAssertTrue(configuration.isUIDesignPreview)
        XCTAssertTrue(configuration.isIsolatedTest)
        XCTAssertFalse(configuration.isReviewBuild)
        XCTAssertEqual(configuration.projectRoot, home.appendingPathComponent("Developer/SiloWell", isDirectory: true))
    }

    func testReviewRuntimeUsesSameSandboxForDownloadsAppsAndEngineProcess() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-integrated")
        let bundle = project.appendingPathComponent("Tests/DownloadsSandbox/Review/SiloWell.app")
        let resources = bundle.appendingPathComponent("Contents/Resources")
        let engine = resources.appendingPathComponent("Engine")
        try FileManager.default.createDirectory(at: engine, withIntermediateDirectories: true)
        for name in ["sort", "rename_journal", "safe_rename", "independent_history", "metadata_reader",
                     "operation_lock", "download_origin", "filename_analyzer", "name_generator", "rename_policy"] {
            try Data().write(to: engine.appendingPathComponent(name + ".py"))
        }
        let config = try SiloWellLaunchConfiguration.resolve(arguments: ["SiloWell"], bundleURL: bundle,
                                                          info: [SiloWellLaunchConfiguration.reviewKey: true])
        let context = try DownloadsRuntimeContext.launch(configuration: config, resourcesDirectory: resources)
        XCTAssertTrue(context.isIsolatedTest)
        XCTAssertEqual(context.downloadsDirectory.path, project.appendingPathComponent("Tests/DownloadsSandbox/Downloads").path)
        XCTAssertTrue(context.validate(context.dataDirectory))
        let process = SortEngineClient(context: context).makeProcess(arguments: ["--history"])
        XCTAssertEqual(process.environment?["SMART_DOWNLOADS_DOWNLOADS"], context.downloadsDirectory.path)
        XCTAssertEqual(process.environment?["SMART_DOWNLOADS_DATA"], context.dataDirectory.path)
        XCTAssertEqual(process.environment?["SMART_DOWNLOADS_TEST_MODE"], "1")
        XCTAssertEqual(process.environment?["TMPDIR"], context.temporaryDirectory.path)
        XCTAssertEqual(AppsInventoryRoots.locations(isTestMode: context.isIsolatedTest, sandboxRoot: context.sandboxRoot),
                       [context.sandboxRoot.appendingPathComponent("AppsInventoryReview/Fixtures", isDirectory: true)])
    }

    func testMissingEngineCannotFallBackToRegularRuntime() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-no-engine")
        let config = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell"], bundleURL: project.appendingPathComponent("Tests/DownloadsSandbox/Review/SiloWell.app"), info: [:])
        XCTAssertThrowsError(try DownloadsRuntimeContext.launch(configuration: config, resourcesDirectory: project))
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("Tests/DownloadsSandbox/Downloads").path))
    }

    func testRegularLaunchRequiresBootstrapSelectedStorageAndNeverFallsBackToLegacyPath() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-selected-storage")
        let bundle = URL(fileURLWithPath: "/SyntheticLaunchHome/Applications/SiloWell.app")
        let resources = project.appendingPathComponent("Resources", isDirectory: true)
        let engine = resources.appendingPathComponent("Engine", isDirectory: true)
        try FileManager.default.createDirectory(at: engine, withIntermediateDirectories: true)
        for name in ["sort", "rename_journal", "safe_rename", "independent_history", "metadata_reader",
                     "operation_lock", "download_origin", "filename_analyzer", "name_generator", "rename_policy"] {
            try Data().write(to: engine.appendingPathComponent(name + ".py"))
        }
        let configuration = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell"], bundleURL: bundle, info: [:], homeDirectory: project
        )
        XCTAssertThrowsError(try DownloadsRuntimeContext.launch(
            configuration: configuration,
            resourcesDirectory: resources
        )) { error in
            XCTAssertEqual(
                error.localizedDescription,
                DownloadsRuntimeContext.ContextError.regularStorageUnavailable.localizedDescription
            )
        }

        let selectedStore = project.appendingPathComponent("SyntheticSupport/SiloWell/DownloadsAutomation", isDirectory: true)
        let context = try DownloadsRuntimeContext.launch(
            configuration: configuration,
            resourcesDirectory: resources,
            regularDataDirectory: selectedStore
        )
        XCTAssertEqual(context.dataDirectory.standardizedFileURL, selectedStore.standardizedFileURL)
        XCTAssertFalse(context.dataDirectory.path.contains("Application Support/Tactra/DownloadsAutomation"))
    }

    func testAppsRejectSymlinkedAncestorAndInvalidTestRoot() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-apps-root")
        let target = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-apps-target")
        try FileManager.default.createDirectory(at: target.appendingPathComponent("Fixtures"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("AppsInventoryReview"), withDestinationURL: target)
        XCTAssertTrue(AppsInventoryRoots.locations(isTestMode: true, sandboxRoot: root).isEmpty)
        XCTAssertTrue(AppsInventoryRoots.locations(isTestMode: true, sandboxRoot: nil).isEmpty)
        XCTAssertTrue(AppsInventoryRoots.locations(isTestMode: true, sandboxRoot: URL(fileURLWithPath: "/Applications")).isEmpty)
    }

    func testRealAppsReviewKeepsDownloadsIsolatedAndIsRestrictedToSandboxReviewBuilds() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-real-apps-review")
        let bundle = project.appendingPathComponent("Tests/DownloadsSandbox/AppsRealReview/SiloWell.app")
        let config = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.realAppsInventoryReviewArgument],
            bundleURL: bundle, info: [:]
        )
        XCTAssertTrue(config.isAppsRealInventoryReview)
        XCTAssertTrue(config.isIsolatedTest)
        XCTAssertTrue(config.isReviewBuild)
        XCTAssertEqual(config.projectRoot.path, project.path)

        let roots = AppsInventoryRoots.locations(
            isTestMode: true, appsRealInventoryReview: true,
            sandboxRoot: project.appendingPathComponent("Tests/DownloadsSandbox"),
            homeDirectory: project.appendingPathComponent("SyntheticHome")
        )
        XCTAssertEqual(roots.map(\.path), [
            "/Applications", "/System/Applications", "/System/Applications/Utilities"
        ])
        XCTAssertFalse(roots.contains { $0.path.contains("DownloadsSandbox") })
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.realAppsInventoryReviewArgument],
            bundleURL: URL(fileURLWithPath: "/Applications/SiloWell.app"), info: [:]
        ))
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", "--downloads-test-mode", SiloWellLaunchConfiguration.realAppsInventoryReviewArgument],
            bundleURL: bundle, info: [:]
        ))
    }

    func testSyntheticAppsReviewRequiresMarkedSandboxAndIsolatesDownloads() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-synthetic-apps")
        let bundle = project.appendingPathComponent("Tests/DownloadsSandbox/SyntheticReview/SiloWell.app")
        let config = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", "--downloads-test-mode", SiloWellLaunchConfiguration.syntheticAppsReviewArgument],
            bundleURL: bundle,
            info: [SiloWellLaunchConfiguration.reviewKey: true,
                   "SiloWellAppsSyntheticReview": true]
        )
        XCTAssertTrue(config.isIsolatedTest)
        XCTAssertTrue(config.isReviewBuild)
        XCTAssertTrue(config.isAppsSyntheticReview)
        XCTAssertFalse(config.isAppsRealInventoryReview)
        XCTAssertEqual(config.projectRoot.path, project.path)

        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.syntheticAppsReviewArgument],
            bundleURL: URL(fileURLWithPath: "/Applications/SiloWell.app"),
            info: [:]
        ))
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.syntheticAppsReviewArgument],
            bundleURL: bundle,
            info: [:]
        ))
        XCTAssertThrowsError(try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.syntheticAppsReviewArgument,
                        SiloWellLaunchConfiguration.realAppsInventoryReviewArgument],
            bundleURL: bundle,
            info: [SiloWellLaunchConfiguration.reviewKey: true]
        ))
    }

    func testSyntheticAppsReviewDiagnosticsDeclareSyntheticInventoryWithoutScanning() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-synthetic-diagnostics")
        let bundleURL = project.appendingPathComponent("Tests/DownloadsSandbox/Review/SiloWell.app")
        let resources = bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let engine = resources.appendingPathComponent("Engine", isDirectory: true)
        try FileManager.default.createDirectory(at: engine, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundleURL.appendingPathComponent("Contents", isDirectory: true),
                                                withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "com.silowell.app", "CFBundleExecutable": "SiloWell"] as NSDictionary)
            .write(to: bundleURL.appendingPathComponent("Contents/Info.plist"))
        for name in ["sort", "rename_journal", "safe_rename", "independent_history", "metadata_reader",
                     "operation_lock", "download_origin", "filename_analyzer", "name_generator", "rename_policy"] {
            try Data().write(to: engine.appendingPathComponent(name + ".py"))
        }
        let categories = resources.appendingPathComponent("SiloWell_SiloWellApp.bundle/Contents/Resources/managed_categories.json")
        try FileManager.default.createDirectory(at: categories.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(DownloadsCategory.managed.map(\.name)).write(to: categories)
        let config = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", "--downloads-test-mode", SiloWellLaunchConfiguration.syntheticAppsReviewArgument],
            bundleURL: bundleURL,
            info: [SiloWellLaunchConfiguration.reviewKey: true, "SiloWellAppsSyntheticReview": true]
        )
        let data = try SiloWellLaunchDiagnostics.report(configuration: config, bundle: Bundle(url: bundleURL)!)
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(report["mode"] as? String, "appsSyntheticReview")
        XCTAssertEqual(report["appsSyntheticReview"] as? Bool, true)
        XCTAssertEqual(report["appsSyntheticItemCount"] as? Int, 59)
        XCTAssertEqual(report["appsScanned"] as? Bool, false)
        XCTAssertEqual(report["watcherStarted"] as? Bool, false)
        XCTAssertTrue((report["downloads"] as? String)?.hasSuffix("Tests/DownloadsSandbox/Downloads") == true)
        XCTAssertEqual(report["appsRoots"] as? [String], [
            project.appendingPathComponent("Tests/DownloadsSandbox/AppsInventoryReview/Fixtures").path
        ])
    }

    func testRealAppsHeadlessDiagnosticsDescribeSourcesWithoutScanningThem() throws {
        let project = try TestFixtureSupport.makeDirectory(for: self, prefix: "launch-real-apps-diagnostics")
        let bundleURL = project.appendingPathComponent("Tests/DownloadsSandbox/Review/SiloWell.app")
        let resources = bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let engine = resources.appendingPathComponent("Engine", isDirectory: true)
        try FileManager.default.createDirectory(at: engine, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundleURL.appendingPathComponent("Contents", isDirectory: true), withIntermediateDirectories: true)
        try ( ["CFBundleIdentifier": "com.silowell.app", "CFBundleExecutable": "SiloWell"] as NSDictionary)
            .write(to: bundleURL.appendingPathComponent("Contents/Info.plist"))
        for name in ["sort", "rename_journal", "safe_rename", "independent_history", "metadata_reader",
                     "operation_lock", "download_origin", "filename_analyzer", "name_generator", "rename_policy"] {
            try Data().write(to: engine.appendingPathComponent(name + ".py"))
        }
        let categories = resources.appendingPathComponent("SiloWell_SiloWellApp.bundle/Contents/Resources/managed_categories.json")
        try FileManager.default.createDirectory(at: categories.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(DownloadsCategory.managed.map(\.name)).write(to: categories)
        let config = try SiloWellLaunchConfiguration.resolve(
            arguments: ["SiloWell", SiloWellLaunchConfiguration.realAppsInventoryReviewArgument],
            bundleURL: bundleURL, info: [:]
        )
        let data = try SiloWellLaunchDiagnostics.report(configuration: config, bundle: Bundle(url: bundleURL)!)
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(report["mode"] as? String, "appsRealInventoryReview")
        XCTAssertEqual(report["appsScanned"] as? Bool, false)
        XCTAssertTrue((report["downloads"] as? String)?.hasSuffix("Tests/DownloadsSandbox/Downloads") == true)
        XCTAssertEqual(report["appsRoots"] as? [String], AppsInventoryRoots.realLocations().map(\.path))
        XCTAssertEqual(report["watcherStarted"] as? Bool, false)
        XCTAssertEqual(report["preferencesAccessed"] as? Bool, false)
    }
}
