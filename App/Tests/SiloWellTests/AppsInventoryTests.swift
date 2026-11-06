import Foundation
import XCTest
@testable import SiloWellApp

final class AppsInventoryTests: XCTestCase {
    private let english = Locale(identifier: "en")
    private let russian = Locale(identifier: "ru")

    func testDisplayPathIsRelativeToSourceAndPreservesNestedFolders() {
        XCTAssertEqual(
            AppsInventoryPresentation.displayPath("/Applications/Example.app", relativeTo: "/Applications"),
            "Example.app"
        )
        XCTAssertEqual(
            AppsInventoryPresentation.displayPath("/System/Applications/Utilities/Example.app", relativeTo: "/System/Applications"),
            "Utilities/Example.app"
        )
        XCTAssertEqual(
            AppsInventoryPresentation.displayPath("/Outside/Example.app", relativeTo: "/Applications"),
            "Example.app"
        )
    }

    func testReadsBasicAppMetadataAndKeepsSourcePath() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-basic")
        let app = try makeApp(in: root, directoryName: "Example.app", metadata: [
            "CFBundleIdentifier": "org.example.app",
            "CFBundleDisplayName": "Example Display",
            "CFBundleShortVersionString": "2.4"
        ])

        let result = AppsInventoryScanner.scan(roots: [root], locale: english)

        XCTAssertEqual(result.items.count, 1)
        XCTAssertEqual(result.items[0].displayName, "Example Display")
        XCTAssertEqual(result.items[0].bundleIdentifier, "org.example.app")
        XCTAssertEqual(result.items[0].version, "2.4")
        XCTAssertEqual(result.items[0].path, app.resolvingSymlinksInPath().path)
        XCTAssertEqual(result.items[0].sourcePath, root.path)
        XCTAssertTrue(result.issues.isEmpty)
    }

    func testHiddenSiloWellUpdateAppIsExcludedButRegularSiloWellAppIsKept() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-service-update")
        let regular = try makeApp(in: root, directoryName: "SiloWell.app", metadata: [
            "CFBundleIdentifier": "com.silowell.app", "CFBundleName": "SiloWell"
        ])
        _ = try makeApp(in: root, directoryName: ".SiloWell-update-20261102-203110.app", metadata: [
            "CFBundleIdentifier": "com.silowell.app", "CFBundleName": "SiloWell Update"
        ])

        let result = AppsInventoryScanner.scan(roots: [root], directoryReader: { url in
            try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []
            )
        })

        XCTAssertEqual(result.items.map(\.path), [regular.resolvingSymlinksInPath().path])
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertFalse(AppsServiceApplicationPolicy.shouldExclude(path: "/Applications/SiloWell.app"))
    }

    func testBackupAndTemporaryRootsAreNotScannedForNestedApps() throws {
        let container = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-service-roots")
        let backupRoot = container.appendingPathComponent(
            ".SiloWell-build76-original-before77-83ab93bc", isDirectory: true
        )
        let updateRoot = container.appendingPathComponent(".SiloWell-update-staging", isDirectory: true)
        _ = try makeApp(in: backupRoot, directoryName: "SiloWell.app", metadata: [
            "CFBundleIdentifier": "com.silowell.app", "CFBundleName": "SiloWell"
        ])
        _ = try makeApp(in: updateRoot, directoryName: "SiloWell.app", metadata: [
            "CFBundleIdentifier": "com.silowell.app", "CFBundleName": "SiloWell"
        ])
        var inspected: [String] = []

        let result = AppsInventoryScanner.scan(roots: [backupRoot, updateRoot], directoryReader: { url in
            inspected.append(url.path)
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        })

        XCTAssertTrue(inspected.isEmpty)
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertTrue(result.issues.isEmpty)
    }

    func testMissingAndMalformedInfoPlistsAreReportedAndSkipped() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-bad-plist")
        let missing = root.appendingPathComponent("Missing.app", isDirectory: true)
        try FileManager.default.createDirectory(at: missing.appendingPathComponent("Contents", isDirectory: true), withIntermediateDirectories: true)
        let malformed = try makeApp(in: root, directoryName: "Malformed.app", metadata: nil)
        try Data("not a plist".utf8).write(to: malformed.appendingPathComponent("Contents/Info.plist"))

        let result = AppsInventoryScanner.scan(roots: [root])

        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.issues.count, 2)
        XCTAssertTrue(result.issues.allSatisfy { $0.message == "apps.error.metadata" })
    }

    func testBundleVersionIsUsedWhenShortVersionIsMissingOrEmpty() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-version-fallback")
        _ = try makeApp(in: root, directoryName: "Fallback.app", metadata: [
            "CFBundleIdentifier": "org.example.fallback",
            "CFBundleDisplayName": "Fallback",
            "CFBundleShortVersionString": " ",
            "CFBundleVersion": "build-19"
        ])

        XCTAssertEqual(AppsInventoryScanner.scan(roots: [root]).items.first?.version, "build-19")
    }

    func testLocalizedDisplayNameUsesRequestedLocaleThenBaseName() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-localized")
        let app = try makeApp(in: root, directoryName: "Names.app", metadata: [
            "CFBundleIdentifier": "org.example.names",
            "CFBundleName": "Generic Name"
        ])
        try writeStrings(["CFBundleDisplayName": "Русское имя"], to: app, localization: "ru")
        try writeStrings(["CFBundleDisplayName": "Base Name"], to: app, localization: "Base")

        XCTAssertEqual(AppsInventoryScanner.scan(roots: [root], locale: russian).items.first?.displayName, "Русское имя")
        XCTAssertEqual(AppsInventoryScanner.scan(roots: [root], locale: Locale(identifier: "fr")).items.first?.displayName, "Base Name")
    }

    func testSymlinkLoopsAndSymlinkAppsAreSkippedWithoutTraversal() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-symlink-loop")
        let utilities = root.appendingPathComponent("Utilities", isDirectory: true)
        try FileManager.default.createDirectory(at: utilities, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: utilities.appendingPathComponent("Loop"), withDestinationURL: utilities)
        let external = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-symlink-target")
        let app = try makeApp(in: external, directoryName: "Outside.app", metadata: [
            "CFBundleIdentifier": "org.example.outside", "CFBundleName": "Outside"
        ])
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Linked.app"), withDestinationURL: app)

        let result = AppsInventoryScanner.scan(roots: [root], utilitiesRoots: [root.path])

        XCTAssertTrue(result.items.isEmpty)
        XCTAssertTrue(result.issues.contains { $0.message == "apps.error.unsafe" })
    }

    func testPathTraversalSymlinkCannotExposeAppOutsideAllowedRoot() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-path-guard")
        let outside = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-outside")
        let app = try makeApp(in: outside, directoryName: "Escaped.app", metadata: [
            "CFBundleIdentifier": "org.example.escaped", "CFBundleName": "Escaped"
        ])
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Escape.app"), withDestinationURL: app)

        let result = AppsInventoryScanner.scan(roots: [root])

        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.issues.filter { $0.message == "apps.error.unsafe" }.count, 1)
    }

    func testSymlinkedInventoryRootIsRejected() throws {
        let container = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-root-guard")
        let actual = container.appendingPathComponent("Actual", isDirectory: true)
        try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: true)
        _ = try makeApp(in: actual, directoryName: "Hidden.app", metadata: [
            "CFBundleIdentifier": "org.example.hidden", "CFBundleName": "Hidden"
        ])
        let alias = container.appendingPathComponent("Alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: actual)

        let result = AppsInventoryScanner.scan(roots: [alias])

        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.issues.first?.message, "apps.error.unsafe")
    }

    func testUtilitiesDirectoryReturnedOutsideRootIsRejected() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-utilities-root")
        let outside = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-utilities-outside")
        let utilities = outside.appendingPathComponent("Utilities", isDirectory: true)
        try FileManager.default.createDirectory(at: utilities, withIntermediateDirectories: true)
        _ = try makeApp(in: utilities, directoryName: "Escaped.app", metadata: [
            "CFBundleIdentifier": "org.example.escaped", "CFBundleName": "Escaped"
        ])

        let result = AppsInventoryScanner.scan(roots: [root], utilitiesRoots: [root.path], directoryReader: { _ in [utilities] })

        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.issues.first?.message, "apps.error.unsafe")
    }

    func testDistinctPathsWithSameBundleIdentifierAndVersionsRemainVisible() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-duplicates")
        _ = try makeApp(in: root, directoryName: "Editor 1.app", metadata: [
            "CFBundleIdentifier": "org.example.editor", "CFBundleDisplayName": "Editor", "CFBundleVersion": "1"
        ])
        _ = try makeApp(in: root, directoryName: "Editor 2.app", metadata: [
            "CFBundleIdentifier": "org.example.editor", "CFBundleDisplayName": "Editor", "CFBundleVersion": "2"
        ])

        let items = AppsInventoryScanner.scan(roots: [root], locale: english).items

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(Set(items.map(\.bundleIdentifier)), ["org.example.editor"])
        XCTAssertEqual(Set(items.map(\.version)), ["1", "2"])
        XCTAssertEqual(Set(items.map(\.path)).count, 2)
    }

    func testSearchHandlesCaseDiacriticsEmojiAndEmptyQuery() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-search-unicode")
        _ = try makeApp(in: root, directoryName: "Café.app", metadata: [
            "CFBundleIdentifier": "test.example.cafe", "CFBundleDisplayName": "Café Atelier"
        ])
        _ = try makeApp(in: root, directoryName: "Emoji.app", metadata: [
            "CFBundleIdentifier": "test.example.emoji", "CFBundleDisplayName": "🎧 Sound Garden"
        ])
        let items = AppsInventoryScanner.scan(roots: [root], locale: english).items

        XCTAssertEqual(AppsInventorySearch.filter(items, query: "CAFE").map(\.displayName), ["Café Atelier"])
        XCTAssertEqual(AppsInventorySearch.filter(items, query: "café").map(\.displayName), ["Café Atelier"])
        XCTAssertEqual(AppsInventorySearch.filter(items, query: "🎧").map(\.displayName), ["🎧 Sound Garden"])
        XCTAssertEqual(AppsInventorySearch.filter(items, query: "  "), items)
        XCTAssertTrue(AppsInventorySearch.filter(items, query: "no such app").isEmpty)
    }

    func testUtilitiesStyleAppsAreListedWithTheirActualContainingFolder() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-utilities")
        let utilities = root.appendingPathComponent("Utilities", isDirectory: true)
        try FileManager.default.createDirectory(at: utilities, withIntermediateDirectories: true)
        _ = try makeApp(in: utilities, directoryName: "Inspector.app", metadata: [
            "CFBundleIdentifier": "test.example.inspector", "CFBundleDisplayName": "Inspector"
        ])

        let result = AppsInventoryScanner.scan(roots: [root], locale: english, utilitiesRoots: [root.path])

        XCTAssertEqual(result.items.count, 1)
        XCTAssertEqual(result.items[0].sourcePath, utilities.path)
    }

    func testMissingBothVersionFieldsUsesFallbackDash() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-no-version")
        _ = try makeApp(in: root, directoryName: "Versionless.app", metadata: [
            "CFBundleIdentifier": "test.example.versionless", "CFBundleName": "Versionless"
        ])

        XCTAssertEqual(AppsInventoryScanner.scan(roots: [root]).items.first?.version, "—")
    }

    func testReviewBuildRequiresExplicitMonotonicVersionAndBuild() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let script = projectRoot.appendingPathComponent("Scripts/build-installable-review-app.sh")
        let source = try String(contentsOf: script, encoding: .utf8)

        XCTAssertTrue(source.contains(": \"${SILOWELL_VERSION:?Set SILOWELL_VERSION explicitly"))
        XCTAssertTrue(source.contains(": \"${SILOWELL_BUILD_NUMBER:?Set SILOWELL_BUILD_NUMBER explicitly"))
    }

    func testGeneratedManualReviewFixturesStayInsideTestModeAndPresentExpectedRows() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let sandbox = projectRoot.appendingPathComponent("Tests/DownloadsSandbox", isDirectory: true)
        let roots = AppsInventoryRoots.locations(isTestMode: true, sandboxRoot: sandbox)
        let result = AppsInventoryScanner.scan(roots: roots, locale: russian,
                                               utilitiesRoots: Set(roots.map(\.path)))

        XCTAssertEqual(roots, [sandbox.appendingPathComponent("AppsInventoryReview/Fixtures", isDirectory: true)])
        XCTAssertEqual(result.items.count, 10)
        XCTAssertEqual(result.issues.filter { $0.message == "apps.error.metadata" }.count, 2)
        XCTAssertEqual(result.issues.filter { $0.message == "apps.error.unsafe" }.count, 1)
        XCTAssertTrue(result.items.contains { $0.displayName == "Планировщик «Маяк»" })
        XCTAssertTrue(result.items.contains { $0.displayName == "🎧 Sound Garden" })
        XCTAssertTrue(result.items.contains { $0.displayName.hasPrefix("Studio") && $0.displayName.count > 100 })
        XCTAssertTrue(result.items.contains { $0.version == "build-042" })
        XCTAssertTrue(result.items.contains { $0.version == "—" })
        XCTAssertTrue(result.items.contains { $0.sourcePath.hasSuffix("/Utilities") })
        XCTAssertTrue(result.items.contains { $0.path.count > 200 })
        for item in result.items {
            let resources = URL(fileURLWithPath: item.path).appendingPathComponent("Contents/Resources")
            let infoData = try Data(contentsOf: URL(fileURLWithPath: item.path).appendingPathComponent("Contents/Info.plist"))
            let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any])
            XCTAssertEqual(info["CFBundleIconFile"] as? String, "AppIcon.icns")
            XCTAssertEqual(info["CFBundleExecutable"] as? String, "FixtureStub")
            XCTAssertTrue(FileManager.default.fileExists(atPath: resources.appendingPathComponent("AppIcon.icns").path))
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: URL(fileURLWithPath: item.path)
                .appendingPathComponent("Contents/MacOS/FixtureStub").path))
        }

        let twins = result.items.filter { $0.bundleIdentifier == "test.silowell.editor" }
        XCTAssertEqual(twins.count, 2)
        XCTAssertEqual(Set(twins.map(\.path)).count, 2)
        XCTAssertEqual(AppsInventorySearch.filter(result.items, query: "ПЛАНИРОВЩИК").count, 1)
        XCTAssertEqual(AppsInventorySearch.filter(result.items, query: "cafe").count, 1)
        XCTAssertEqual(AppsInventorySearch.filter(result.items, query: "🎧").count, 1)
        XCTAssertEqual(AppsInventorySearch.filter(result.items, query: " \n "), result.items)
        XCTAssertEqual(AppsInventoryScanner.scan(roots: roots, locale: russian,
                                                 utilitiesRoots: Set(roots.map(\.path))), result)
    }

    @MainActor
    func testRefreshReplacesPreviouslyVisibleRowsWhenNewScanIsEmpty() async throws {
        let calls = AppsRefreshCallCounter()
        let stale = AppsInventoryItem(path: "/sandbox/Old.app", bundleIdentifier: "test.old",
                                      displayName: "Old fixture", version: "1", sourcePath: "/sandbox")
        let model = AppsInventoryModel(isTestMode: true, sandboxRoot: nil, scanner: { _, _, _ in
            calls.next() == 1
                ? AppsInventoryResult(items: [stale], issues: [])
                : AppsInventoryResult(items: [], issues: [])
        })

        model.refresh(locale: english)
        for _ in 0..<200 where !model.hasLoaded { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(model.items, [stale])

        model.refresh(locale: russian)
        for _ in 0..<200 where model.isLoading { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertTrue(model.issues.isEmpty)
    }

    @MainActor
    func testPackageGroupsStartCollapsedAndExpansionSurvivesRefresh() async throws {
        let model = AppsInventoryModel(isTestMode: true, sandboxRoot: nil, scanner: { _, _, _ in
            AppsInventoryResult(items: [], issues: [])
        })
        XCTAssertTrue(model.expandedPackageGroups.isEmpty)
        model.setPackageGroup(.homebrewFormula, expanded: true)
        model.setPackageGroup(.macOSApplication, expanded: true)
        XCTAssertEqual(model.expandedPackageGroups, [.homebrewFormula])

        model.refresh(locale: english)
        for _ in 0..<500 where model.isLoading { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(model.expandedPackageGroups, [.homebrewFormula])
        model.setPackageGroup(.homebrewCask, expanded: true)
        XCTAssertEqual(model.expandedPackageGroups, [.homebrewFormula, .homebrewCask])
    }

    @MainActor
    func testRefreshFailureKeepsLastGoodRowsAndSuccessfulRetryClearsError() async throws {
        let calls = AppsRefreshCallCounter()
        let previous = AppsInventoryItem(path: "/sandbox/Previous.app", bundleIdentifier: "test.previous",
                                          displayName: "Previous", version: "1", sourcePath: "/sandbox")
        let updated = AppsInventoryItem(path: "/sandbox/Updated.app", bundleIdentifier: "test.updated",
                                        displayName: "Updated", version: "2", sourcePath: "/sandbox")
        let issue = AppsInventoryIssue(path: "/sandbox/Fixtures", message: "apps.error.read")
        let model = AppsInventoryModel(isTestMode: true, sandboxRoot: nil, scanner: { _, _, _ in
            switch calls.next() {
            case 1: AppsInventoryResult(items: [previous], issues: [])
            case 2: AppsInventoryResult(items: [], issues: [issue])
            default: AppsInventoryResult(items: [updated], issues: [])
            }
        })

        model.refresh(locale: english)
        for _ in 0..<500 where model.isLoading { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(model.items, [previous])

        model.refresh(locale: english)
        for _ in 0..<500 where model.isLoading { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(model.items, [previous], "A failed refresh must keep the last complete list visible.")
        XCTAssertEqual(model.loadError, issue)

        model.refresh(locale: russian)
        for _ in 0..<500 where model.isLoading { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(model.items, [updated])
        XCTAssertNil(model.loadError)
        XCTAssertTrue(model.issues.isEmpty)
    }

    @MainActor
    func testPartialManagerRefreshPreservesOnlyThatManagersLastKnownPackages() async throws {
        let calls = AppsRefreshCallCounter()
        let previousApp = AppsInventoryItem(path: "/sandbox/Old.app", bundleIdentifier: "test.old",
                                             displayName: "Old", version: "1", sourcePath: "/sandbox")
        let refreshedApp = AppsInventoryItem(path: "/sandbox/New.app", bundleIdentifier: "test.new",
                                             displayName: "New", version: "2", sourcePath: "/sandbox")
        let formula = AppsInventoryItem(path: "package://homebrewFormula/git", bundleIdentifier: "",
                                        displayName: "git", version: "2.45", sourcePath: "Homebrew Formula",
                                        kind: .homebrewFormula, managerIdentifier: "homebrew/core/git",
                                        installationManager: .homebrewFormula)
        let model = AppsInventoryModel(isTestMode: true, sandboxRoot: nil, scanner: { _, _, _ in
            if calls.next() == 1 { return AppsInventoryResult(items: [previousApp, formula], issues: []) }
            return AppsInventoryResult(items: [refreshedApp], issues: [
                AppsInventoryIssue(path: "", message: "apps.error.managerTimeout", kind: .homebrewFormula)
            ])
        })

        model.refresh(locale: english)
        for _ in 0..<500 where model.isLoading { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(Set(model.items.map(\.id)), Set([previousApp.id, formula.id]))

        model.refresh(locale: english)
        for _ in 0..<500 where model.isLoading { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(Set(model.items.map(\.id)), Set([refreshedApp.id, formula.id]))
        XCTAssertEqual(model.items.first(where: { $0.kind == .homebrewFormula })?.version, "2.45")
        XCTAssertEqual(model.issues.first?.kind, .homebrewFormula)
    }

    @MainActor
    func testLegacyNPMRowsAndIssuesAreFilteredFromPublishedInventory() async throws {
        let app = AppsInventoryItem(path: "/sandbox/Editor.app", bundleIdentifier: "test.editor",
                                    displayName: "Editor", version: "1", sourcePath: "/sandbox")
        let formula = AppsInventoryItem(path: "package://homebrewFormula/git", bundleIdentifier: "",
                                        displayName: "git", version: "2.45", sourcePath: "Homebrew Formula",
                                        kind: .homebrewFormula, managerIdentifier: "git", installationManager: .homebrewFormula)
        let npm = AppsInventoryItem(path: "package://npm/corepack", bundleIdentifier: "",
                                    displayName: "corepack", version: "0.31.0", sourcePath: "npm",
                                    kind: .npmGlobal, managerIdentifier: "corepack", installationManager: .npmGlobal)
        let npmIssue = AppsInventoryIssue(path: "npm", message: "legacy", kind: .npmGlobal)
        let model = AppsInventoryModel(isTestMode: true, sandboxRoot: nil, scanner: { _, _, _ in
            AppsInventoryResult(items: [app, formula, npm], issues: [npmIssue])
        })

        model.refresh(locale: english)
        for _ in 0..<500 where model.isLoading { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(Set(model.items.map(\.id)), Set([app.id, formula.id]))
        XCTAssertEqual(Set(model.items.map(\.kind)), [.macOSApplication, .homebrewFormula])
        XCTAssertTrue(model.issues.isEmpty)
    }

    @MainActor
    func testMissingSandboxRootsSetARecoverableLoadError() async throws {
        let model = AppsInventoryModel(isTestMode: true, sandboxRoot: nil)

        model.refresh(locale: english)
        for _ in 0..<500 where model.isLoading { try await Task.sleep(for: .milliseconds(2)) }

        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.loadError?.message, "apps.error.noSources")
    }

    func testSearchAndBackupComparisonHandleLargeSyntheticInventory() throws {
        let items = (0..<5_000).map { index in
            AppsInventoryItem(path: "/sandbox/App-\(index).app", bundleIdentifier: "test.app.\(index)",
                              displayName: "Synthetic App \(index)", version: "1", sourcePath: "/sandbox")
        }
        let matches = AppsInventorySearch.filter(items, query: "Synthetic App 49")
        XCTAssertEqual(matches.count, 111)
        let document = try AppsBackupCodec.document(items: Array(items.prefix(1_000)))
        XCTAssertEqual(AppsBackupMatcher.compare(document, with: items).count, 1_000)
    }

    func testStableSortUsesLocalizedNameThenBundleIdentifierThenPath() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-stable-sort")
        _ = try makeApp(in: root, directoryName: "z.app", metadata: [
            "CFBundleIdentifier": "org.z", "CFBundleDisplayName": "Same"
        ])
        _ = try makeApp(in: root, directoryName: "b.app", metadata: [
            "CFBundleIdentifier": "org.a", "CFBundleDisplayName": "Same"
        ])
        _ = try makeApp(in: root, directoryName: "a.app", metadata: [
            "CFBundleIdentifier": "org.a", "CFBundleDisplayName": "Same"
        ])
        _ = try makeApp(in: root, directoryName: "zulu.app", metadata: [
            "CFBundleIdentifier": "org.zulu", "CFBundleDisplayName": "Zulu"
        ])

        let first = AppsInventoryScanner.scan(roots: [root], locale: english).items
        let second = AppsInventoryScanner.scan(roots: [root], locale: english).items

        XCTAssertEqual(first, second)
        XCTAssertEqual(first.map(\.bundleIdentifier), ["org.a", "org.a", "org.z", "org.zulu"])
        XCTAssertEqual(first.map(\.path), first.map(\.path).sorted())
    }

    func testScannerDoesNotRecurseIntoUnapprovedSubfolders() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-depth-limit")
        let nested = root.appendingPathComponent("Other/Deep", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        _ = try makeApp(in: nested, directoryName: "Nested.app", metadata: [
            "CFBundleIdentifier": "org.example.nested", "CFBundleName": "Nested"
        ])

        XCTAssertTrue(AppsInventoryScanner.scan(roots: [root]).items.isEmpty)
    }

    func testDirectoryReadPermissionFailureReturnsGracefulIssue() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-read-error")
        let result = AppsInventoryScanner.scan(roots: [root], directoryReader: { _ in
            throw CocoaError(.fileReadNoPermission)
        })

        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.issues, [AppsInventoryIssue(path: root.path, message: "apps.error.read")])
    }

    func testUnicodeCyrillicSearchMatchesDisplayNameBundleIDAndPath() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-search")
        _ = try makeApp(in: root, directoryName: "Почта.app", metadata: [
            "CFBundleIdentifier": "ru.example.poisk", "CFBundleDisplayName": "Почта"
        ])
        let items = AppsInventoryScanner.scan(roots: [root], locale: russian).items

        XCTAssertEqual(AppsInventorySearch.filter(items, query: "ПОЧТА").count, 1)
        XCTAssertEqual(AppsInventorySearch.filter(items, query: "EXAMPLE.POISK").count, 1)
        XCTAssertEqual(AppsInventorySearch.filter(items, query: root.lastPathComponent).count, 1)
        XCTAssertTrue(AppsInventorySearch.filter(items, query: "  ").isEmpty == false)
    }

    func testScannerDoesNotModifyApplicationBundles() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-read-only")
        let app = try makeApp(in: root, directoryName: "Read Only.app", metadata: [
            "CFBundleIdentifier": "org.example.readonly", "CFBundleName": "Read Only", "CFBundleVersion": "1"
        ])
        let before = try snapshot(app)

        _ = AppsInventoryScanner.scan(roots: [root], locale: english)

        XCTAssertEqual(try snapshot(app), before)
    }

    func testTestModeSelectsOnlySandboxFixturesAndNeverStandardApplicationRoots() throws {
        let sandbox = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-test-mode")
        let roots = AppsInventoryRoots.locations(isTestMode: true, sandboxRoot: sandbox)

        XCTAssertEqual(roots, [sandbox.appendingPathComponent("AppsInventoryReview/Fixtures", isDirectory: true)])
        XCTAssertFalse(roots.contains(URL(fileURLWithPath: "/Applications", isDirectory: true)))
        XCTAssertFalse(roots.contains(URL(fileURLWithPath: "/System/Applications", isDirectory: true)))
        XCTAssertTrue(AppsInventoryRoots.locations(isTestMode: true, sandboxRoot: nil).isEmpty)
    }

    func testScannerSkipsSystemApplicationRootsBeforeReadingDirectories() {
        var inspected: [String] = []
        let result = AppsInventoryScanner.scan(
            roots: [URL(fileURLWithPath: "/System/Applications"),
                    URL(fileURLWithPath: "/System/Applications/Utilities")],
            directoryReader: { url in
                inspected.append(url.path)
                return []
            }
        )

        XCTAssertTrue(inspected.isEmpty)
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertTrue(result.issues.isEmpty)
    }

    @MainActor
    func testOverlappingRefreshCancelsOlderWorkAndAppliesLatestError() async throws {
        let box = AppsRefreshCallCounter()
        let issue = AppsInventoryIssue(path: "fixture", message: "apps.error.read")
        let model = AppsInventoryModel(isTestMode: true, sandboxRoot: nil, scanner: { _, _, isCancelled in
            let call = box.next()
            if call == 1 {
                while !isCancelled() { Thread.sleep(forTimeInterval: 0.002) }
                return AppsInventoryResult(items: [], issues: [])
            }
            return AppsInventoryResult(items: [], issues: [issue])
        })

        model.refresh(locale: english)
        while box.value == 0 { try await Task.sleep(for: .milliseconds(2)) }
        model.refresh(locale: russian)
        for _ in 0..<100 where model.isLoading { try await Task.sleep(for: .milliseconds(2)) }

        XCTAssertTrue(box.value >= 2)
        XCTAssertFalse(model.isLoading)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.issues, [issue])
    }

    @MainActor
    func testCancelRefreshStopsLoadingAndDoesNotPublishCancelledResult() async throws {
        let started = AppsRefreshCallCounter()
        let model = AppsInventoryModel(isTestMode: true, sandboxRoot: nil, scanner: { _, _, isCancelled in
            started.increment()
            while !isCancelled() { Thread.sleep(forTimeInterval: 0.002) }
            return AppsInventoryResult(items: [], issues: [AppsInventoryIssue(path: "cancelled", message: "apps.error.read")])
        })

        model.refresh(locale: english)
        while started.value == 0 { try await Task.sleep(for: .milliseconds(2)) }
        model.cancelRefresh()
        try await Task.sleep(for: .milliseconds(10))

        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.hasLoaded)
        XCTAssertTrue(model.issues.isEmpty)
    }

    private func makeApp(in root: URL, directoryName: String, metadata: [String: Any]?) throws -> URL {
        let app = root.appendingPathComponent(directoryName, isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        if let metadata {
            let data = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
        }
        return app
    }

    private func writeStrings(_ values: [String: String], to app: URL, localization: String) throws {
        let directory = app.appendingPathComponent("Contents/Resources/\(localization).lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let content = values.map { "\"\($0.key)\" = \"\($0.value)\";" }.joined(separator: "\n")
        let data = Data(content.utf8)
        try data.write(to: directory.appendingPathComponent("InfoPlist.strings"))
    }

    private func snapshot(_ root: URL) throws -> [String: Data] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var result: [String: Data] = [:]
        for case let url as URL in enumerator where !url.hasDirectoryPath {
            result[url.path] = try Data(contentsOf: url)
        }
        return result
    }
}

private final class AppsRefreshCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func next() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
    func increment() { _ = next() }
}
