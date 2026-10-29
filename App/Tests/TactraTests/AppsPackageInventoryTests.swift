import Foundation
import XCTest
@testable import TactraApp

final class AppsPackageInventoryTests: XCTestCase {
    private static let brewJSON = #"""
    {"formulae":[{"name":"git","full_name":"homebrew/core/git","installed":[{"version":"2.45"},{"version":"2.44"}]}],
     "casks":[{"token":"example-editor","full_token":"homebrew/cask/example-editor","name":["Example Editor"],"version":"4.2","installed":"4.2","bundle":"com.example.editor","artifacts":[{"app":[["Example Editor.app",{"target":"/Applications/Example Editor.app"}]]}]}]}
    """#

    private func app(_ name: String = "Example Editor", bundleID: String = "com.example.editor") -> AppsInventoryItem {
        AppsInventoryItem(path: "/Applications/\(name).app", bundleIdentifier: bundleID,
                          displayName: name, version: "4.2", sourcePath: "/Applications")
    }


    func testFontCaskRemainsPackageWhenItHasNoApplicationArtifact() {
        let json = #"""
        {"formulae":[],"casks":[{"token":"font-hack-nerd-font","full_token":"homebrew/cask/font-hack-nerd-font","name":["Hack Nerd Font"],"version":"3.5.1","installed":"3.5.1","artifacts":[{"font":["HackNerdFont-Regular.ttf"]}]}]}
        """#
        let parsed = try! XCTUnwrap(AppsPackageManagerReader.parseHomebrew(Data(json.utf8)))
        let result = AppsPackageManagerReader.mergeCaskApplications(
            applicationItems: [], packageItems: parsed.items,
            caskBundleIdentifiers: parsed.caskBundleIdentifiers,
            caskApplicationNames: parsed.caskApplicationNames
        )
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.kind, .homebrewCask)
        XCTAssertEqual(result.first?.displayName, "Hack Nerd Font")
        XCTAssertEqual(result.first?.managerIdentifier, "homebrew:cask:homebrew/cask/font-hack-nerd-font")
    }

    func testCaskCountsIncludeAppLinkedCasksAndStandaloneFontsOnce() throws {
        let json = #"""
        {"formulae":[],"casks":[
          {"token":"editor","name":["Editor"],"version":"4.2","installed":"4.2","bundle":"com.example.editor","artifacts":[{"app":["Editor.app"]}]},
          {"token":"font-hack","name":["Hack Nerd Font"],"version":"3.5.1","installed":"3.5.1","artifacts":[{"font":["HackNerdFont-Regular.ttf"]}]}
        ]}
        """#
        let parsed = try XCTUnwrap(AppsPackageManagerReader.parseHomebrew(Data(json.utf8)))
        let merged = AppsPackageManagerReader.mergeCaskApplications(
            applicationItems: [app("Editor")], packageItems: parsed.items,
            caskBundleIdentifiers: parsed.caskBundleIdentifiers,
            caskApplicationNames: parsed.caskApplicationNames
        )

        XCTAssertEqual(merged.filter { $0.kind == .homebrewCask }.map(\.displayName), ["Hack Nerd Font"])
        XCTAssertEqual(merged.first { $0.kind == .macOSApplication }?.managerIdentifier, "homebrew:cask:editor")
        XCTAssertEqual(AppsCaskInventoryCounts.count(merged),
                       AppsCaskInventoryCounts(listedSeparately: 1, installed: 2, linkedToApplications: 1))
    }

    func testParsesInstalledFormulaCaskAndNPMAndLinksCaskByUniqueBundleID() {
        let npmJSON = #"{"dependencies":{"typescript":{"version":"5.9.2"},"@scope/tool":{"version":"2.1.0"}}}"#
        let reader = AppsPackageManagerReader(
            isTestMode: false,
            brewExecutable: URL(fileURLWithPath: "/mock/brew"),
            npmExecutable: URL(fileURLWithPath: "/mock/npm"),
            resolveExecutables: false,
            commandRunner: { executable, _, _, _, _ in
                executable.lastPathComponent == "brew"
                    ? .success(Self.brewJSON)
                    : .success(npmJSON)
            }
        )
        let result = reader.scan(applicationItems: [app()])

        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertEqual(result.items.count, 4) // app, formula, and two global npm packages
        let linkedApp = try! XCTUnwrap(result.items.first { $0.kind == .macOSApplication })
        XCTAssertEqual(linkedApp.bundleIdentifier, "com.example.editor")
        XCTAssertEqual(linkedApp.installationManager, .homebrewCask)
        XCTAssertEqual(linkedApp.managerIdentifier, "homebrew:cask:homebrew/cask/example-editor")
        XCTAssertFalse(result.items.contains { $0.kind == .homebrewCask }, "The cask and its uniquely identified .app must export as one logical record.")
        XCTAssertEqual(result.items.first { $0.kind == .homebrewFormula }?.version, "2.44, 2.45")
        XCTAssertEqual(result.items.filter { $0.kind == .npmGlobal }.count, 2)
    }

    func testDoesNotLinkCaskWhenBundleIdentityIsAmbiguous() {
        let json = #"""
        {"formulae":[],"casks":[
          {"token":"one","name":["One"],"version":"1","installed":"1","bundle":"com.example.same"},
          {"token":"two","name":["Two"],"version":"2","installed":"2","bundle":"com.example.same"}]}
        """#
        let parsed = AppsPackageManagerReader.parseHomebrew(Data(json.utf8))
        XCTAssertNotNil(parsed)
        let result = AppsPackageManagerReader.mergeCaskApplications(
            applicationItems: [app("Same", bundleID: "com.example.same")],
            packageItems: parsed!.items,
            caskBundleIdentifiers: parsed!.caskBundleIdentifiers
        )
        XCTAssertEqual(result.filter { $0.kind == .macOSApplication }.count, 1)
        XCTAssertEqual(result.filter { $0.kind == .homebrewCask }.count, 2)
        XCTAssertNil(result.first { $0.kind == .macOSApplication }?.managerIdentifier)
        XCTAssertEqual(AppsCaskInventoryCounts.count(result).installed, 2,
                       "Ambiguous bundle mappings remain two standalone Cask records.")
    }

    func testDeclaredAppArtifactNameAloneDoesNotProveCaskOwnership() {
        let json = #"""
        {"formulae":[],"casks":[{"token":"sample","name":["Sample"],"version":"1","installed":"1","artifacts":[{"app":[["Sample.app",{"target":"/Applications/Sample.app"}]]}]}]}
        """#
        let parsed = try! XCTUnwrap(AppsPackageManagerReader.parseHomebrew(Data(json.utf8)))
        let app = AppsInventoryItem(path: "/Applications/Sample.app", bundleIdentifier: "com.example.sample",
                                    displayName: "Sample", version: "1", sourcePath: "/Applications")
        let result = AppsPackageManagerReader.mergeCaskApplications(
            applicationItems: [app], packageItems: parsed.items,
            caskBundleIdentifiers: parsed.caskBundleIdentifiers,
            caskApplicationNames: parsed.caskApplicationNames
        )
        XCTAssertEqual(result.count, 2)
        XCTAssertNil(result.first(where: { $0.kind == .macOSApplication })?.installationManager)
        XCTAssertEqual(result.filter { $0.kind == .homebrewCask }.count, 1)
    }

    func testDoesNotLinkCaskByAppArtifactWhenMultipleBundlesShareItsName() {
        let json = #"""
        {"formulae":[],"casks":[{"token":"sample","name":["Sample"],"version":"1","installed":"1","artifacts":[{"app":["Sample.app"]}]}]}
        """#
        let parsed = try! XCTUnwrap(AppsPackageManagerReader.parseHomebrew(Data(json.utf8)))
        let result = AppsPackageManagerReader.mergeCaskApplications(
            applicationItems: [
                AppsInventoryItem(path: "/Applications/Sample.app", bundleIdentifier: "com.example.one",
                                  displayName: "Sample One", version: "1", sourcePath: "/Applications"),
                AppsInventoryItem(path: "/Users/test/Applications/Sample.app", bundleIdentifier: "com.example.two",
                                  displayName: "Sample Two", version: "1", sourcePath: "/Users/test/Applications")
            ],
            packageItems: parsed.items,
            caskBundleIdentifiers: parsed.caskBundleIdentifiers,
            caskApplicationNames: parsed.caskApplicationNames
        )
        XCTAssertEqual(result.filter { $0.kind == .macOSApplication }.count, 2)
        XCTAssertEqual(result.filter { $0.kind == .homebrewCask }.count, 1)
        XCTAssertTrue(result.filter { $0.kind == .macOSApplication }.allSatisfy { $0.managerIdentifier == nil })
    }

    func testTwoStrataCopiesWithSameBundleIDRemainSeparateAndUnowned() throws {
        let json = #"{"formulae":[],"casks":[{"token":"strata","name":["Strata"],"version":"0.7.5","installed":"0.7.5","bundle":"dev.strata.app","artifacts":[{"app":["Strata.app"]}]}]}"#
        let parsed = try XCTUnwrap(AppsPackageManagerReader.parseHomebrew(Data(json.utf8)))
        let copies = ["0.1.0", "0.7.5"].map { version in
            AppsInventoryItem(path: "/Applications/Strata \(version).app", bundleIdentifier: "dev.strata.app",
                              displayName: "Strata", version: version, sourcePath: "/Applications")
        }
        let result = AppsPackageManagerReader.mergeCaskApplications(
            applicationItems: copies, packageItems: parsed.items,
            caskBundleIdentifiers: parsed.caskBundleIdentifiers,
            caskApplicationNames: parsed.caskApplicationNames
        )
        XCTAssertEqual(result.filter { $0.kind == .macOSApplication }.count, 2)
        XCTAssertEqual(result.filter { $0.kind == .homebrewCask }.count, 1)
        XCTAssertTrue(result.filter { $0.kind == .macOSApplication }.allSatisfy { $0.managerIdentifier == nil })
    }

    func testCaskReceiptScannerValidInvalidMissingAndCustomPrefix() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "cask-receipts")
        let prefix = directory.appendingPathComponent("custom-prefix", isDirectory: true)
        let caskroom = prefix.appendingPathComponent("Caskroom", isDirectory: true)
        let receipt = caskroom.appendingPathComponent("editor/4.2/.metadata/123/INSTALL_RECEIPT.json")
        try FileManager.default.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"token":"editor","version":"4.2","installed_on_request":true}"#.utf8).write(to: receipt)
        let invalid = caskroom.appendingPathComponent("broken/1/.metadata/123/INSTALL_RECEIPT.json")
        try FileManager.default.createDirectory(at: invalid.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"token":"wrong","version":"1"}"#.utf8).write(to: invalid)
        XCTAssertEqual(AppsPackageManagerReader.brewPrefix(for: prefix.appendingPathComponent("bin/brew")), prefix)
        let receipts = AppsCaskReceiptScanner.scan(caskroomRoot: caskroom)
        XCTAssertEqual(receipts["editor"]?.version, "4.2")
        XCTAssertNil(receipts["broken"])
        XCTAssertNil(receipts["missing"])
    }

    func testCaskReceiptScannerMarksTokenVersionCollisionUnverifiedAndSupportsBothPrefixLayouts() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "cask-prefix-layouts")
        for relativePrefix in ["opt/homebrew", "usr/local"] {
            let prefix = directory.appendingPathComponent(relativePrefix, isDirectory: true)
            try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
            XCTAssertEqual(AppsPackageManagerReader.brewPrefix(for: prefix.appendingPathComponent("bin/brew")), prefix)
        }
        let root = directory.appendingPathComponent("Caskroom", isDirectory: true)
        for version in ["1.0", "2.0"] {
            let receipt = root.appendingPathComponent("same-token/\(version)/.metadata/123/INSTALL_RECEIPT.json")
            try FileManager.default.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{\"token\":\"same-token\",\"version\":\"\(version)\"}".utf8).write(to: receipt)
        }
        XCTAssertNil(AppsCaskReceiptScanner.scan(caskroomRoot: root)["same-token"],
                     "Two receipt versions for one token cannot prove a unique installed version.")
    }

    func testCaskReceiptScannerRejectsSymlinkEscape() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "cask-symlink")
        let root = directory.appendingPathComponent("Caskroom", isDirectory: true)
        let outside = directory.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: outside)
        XCTAssertTrue(AppsCaskReceiptScanner.scan(caskroomRoot: root).isEmpty)
    }

    func testCaskReceiptScannerSupportsCurrentRootMetadataLayoutAndUsesDirectoryToken() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "cask-root-metadata")
        let root = directory.appendingPathComponent("arbitrary-prefix/Caskroom", isDirectory: true)
        let version = root.appendingPathComponent("editor/4.2", isDirectory: true)
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        let receipt = root.appendingPathComponent("editor/.metadata/INSTALL_RECEIPT.json")
        try FileManager.default.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = #"{"source":{"version":"4.2"},"uninstall_artifacts":[{"app":["Editor.app"]}]}"#
        try Data(json.utf8).write(to: receipt)

        let result = AppsCaskReceiptScanner.scan(caskroomRoot: root)
        XCTAssertEqual(result["editor"]?.token, "editor")
        XCTAssertEqual(result["editor"]?.version, "4.2")
        XCTAssertTrue(result["editor"]?.versionMatchesDirectory == true)
        XCTAssertEqual(result["editor"]?.applicationNames, ["editor.app"])
    }

    func testCaskReceiptScannerSupportsRootGenerationAndVersionLocalDirectReceipts() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "cask-metadata-formats")
        let root = directory.appendingPathComponent("custom/Caskroom", isDirectory: true)
        let generated = root.appendingPathComponent("one/.metadata/20261030/INSTALL_RECEIPT.json")
        try FileManager.default.createDirectory(at: generated.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"source":{"version":"1.0"}}"#.utf8).write(to: generated)
        let versionLocal = root.appendingPathComponent("two/2.0/.metadata/INSTALL_RECEIPT.json")
        try FileManager.default.createDirectory(at: versionLocal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"token":"two","version":"2.0"}"#.utf8).write(to: versionLocal)

        let result = AppsCaskReceiptScanner.scan(caskroomRoot: root)
        XCTAssertEqual(result["one"]?.version, "1.0")
        XCTAssertEqual(result["two"]?.version, "2.0")
        XCTAssertTrue(result["one"]?.versionMatchesDirectory == true)
        XCTAssertTrue(result["two"]?.versionMatchesDirectory == true)
    }

    func testCaskReceiptScannerInfersVersionFromSingleDirectoryAndMarksConflicts() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "cask-receipt-version-evidence")
        let root = directory.appendingPathComponent("prefix/Caskroom", isDirectory: true)
        let incomplete = root.appendingPathComponent("incomplete/1.2", isDirectory: true)
        try FileManager.default.createDirectory(at: incomplete, withIntermediateDirectories: true)
        let incompleteReceipt = root.appendingPathComponent("incomplete/.metadata/INSTALL_RECEIPT.json")
        try FileManager.default.createDirectory(at: incompleteReceipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"homebrew_version":"4.3"}"#.utf8).write(to: incompleteReceipt)

        let conflicting = root.appendingPathComponent("conflict/1.0", isDirectory: true)
        try FileManager.default.createDirectory(at: conflicting, withIntermediateDirectories: true)
        let conflictReceipt = root.appendingPathComponent("conflict/.metadata/INSTALL_RECEIPT.json")
        try FileManager.default.createDirectory(at: conflictReceipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"source":{"version":"2.0"}}"#.utf8).write(to: conflictReceipt)

        let receipts = AppsCaskReceiptScanner.scan(caskroomRoot: root)
        XCTAssertEqual(receipts["incomplete"]?.version, "1.2")
        XCTAssertFalse(receipts["conflict"]?.versionMatchesDirectory ?? true)
    }

    func testCaskWithoutReceiptVersionOrVersionDirectoryRemainsUnverified() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "cask-no-version-evidence")
        let root = directory.appendingPathComponent("prefix/Caskroom", isDirectory: true)
        let receipt = root.appendingPathComponent("font-only/.metadata/INSTALL_RECEIPT.json")
        try FileManager.default.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"uninstall_artifacts":[{"font":["Example.ttf"]}]}"#.utf8).write(to: receipt)
        XCTAssertNil(AppsCaskReceiptScanner.scan(caskroomRoot: root)["font-only"])
    }

    func testCaskArtifactAndReceiptProveUniqueAppLinkWithoutBundleField() throws {
        let json = #"{"formulae":[],"casks":[{"token":"example-app","name":["Example App"],"version":"1.0","installed":"1.0","artifacts":[{"app":["Example App.app"]}]}]}"#
        let parsed = try XCTUnwrap(AppsPackageManagerReader.parseHomebrew(Data(json.utf8)))
        let receipt = AppsCaskReceiptScanner.Receipt(token: "example-app", version: "1.0",
                                                     applicationNames: ["example app.app"], versionMatchesDirectory: true)
        let verifiedPackages = AppsPackageManagerReader.applyingReceiptVerification(["example-app": receipt], to: parsed.items)
        let merged = AppsPackageManagerReader.mergeCaskApplications(
            applicationItems: [AppsInventoryItem(path: "/Applications/Example App.app", bundleIdentifier: "com.example.app",
                                                 displayName: "Example App", version: "1.4", sourcePath: "/Applications")],
            packageItems: verifiedPackages,
            caskBundleIdentifiers: parsed.caskBundleIdentifiers,
            caskApplicationNames: parsed.caskApplicationNames,
            caskReceiptApplicationNames: ["homebrew:cask:example-app": receipt.applicationNames]
        )
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.installationManager, .homebrewCask)
        XCTAssertEqual(merged.first?.managerIdentifier, "homebrew:cask:example-app")
        XCTAssertEqual(merged.first?.version, "1.4", "An app auto-update does not invalidate its artifact and receipt ownership evidence.")
        XCTAssertEqual(AppsCaskInventoryCounts.count(merged), AppsCaskInventoryCounts(listedSeparately: 0, installed: 1, linkedToApplications: 1))
    }

    func testReceiptVersionCollisionIsMarkedStaleWithoutDroppingCask() throws {
        let item = AppsInventoryItem(path: "package://homebrewCask/editor", bundleIdentifier: "", displayName: "Editor",
                                     version: "4.3", sourcePath: "Homebrew Cask", kind: .homebrewCask,
                                     managerIdentifier: "homebrew:cask:editor", installationManager: .homebrewCask)
        let result = AppsPackageManagerReader.applyingReceiptVerification(
            ["editor": .init(token: "editor", version: "4.2", applicationNames: [], versionMatchesDirectory: true)], to: [item]
        )
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(try XCTUnwrap(result.first).caskReceiptVerification, .stale)
    }

    func testNPMRejectsMalformedJSONAndKeepsEmptyCatalogValid() {
        XCTAssertNil(AppsPackageManagerReader.parseNPM(Data("not-json".utf8)))
        let unknownVersion = try! XCTUnwrap(AppsPackageManagerReader.parseNPM(Data(#"{"dependencies":{"tool":{}}}"#.utf8)))
        XCTAssertEqual(unknownVersion.missingVersions, ["tool"])
        XCTAssertFalse(unknownVersion.hasInvalidEntries)
        XCTAssertEqual(AppsPackageManagerReader.parseNPM(Data(#"{"dependencies":{}}"#.utf8))?.items.count, 0)
    }

    func testNPMAcceptsRootOnlyEmptyCatalogAndRejectsInvalidDependencyShape() throws {
        let empty = try XCTUnwrap(AppsPackageManagerReader.parseNPM(
            Data(#"{"name":"global","version":"1.0.0","path":"/prefix"}"#.utf8)
        ))
        XCTAssertTrue(empty.items.isEmpty)
        XCTAssertFalse(empty.hasInvalidEntries)

        let absentDependencies = try XCTUnwrap(AppsPackageManagerReader.parseNPM(
            Data(#"{"name":"global","version":"1.0.0","problems":["unmet dependency"]}"#.utf8)
        ))
        XCTAssertTrue(absentDependencies.items.isEmpty)
        XCTAssertEqual(absentDependencies.problemCount, 1)
        XCTAssertTrue(absentDependencies.hasInvalidEntries)

        XCTAssertNil(AppsPackageManagerReader.parseNPM(Data(#"{"name":"global","version":"1","dependencies":null}"#.utf8)))
        XCTAssertNil(AppsPackageManagerReader.parseNPM(Data(#"{"unexpected":true}"#.utf8)))
    }

    func testNPMMixedJSONKeepsValidRowsAndMarksPartialEntries() throws {
        let parsed = try XCTUnwrap(AppsPackageManagerReader.parseNPM(
            Data(#"{"name":"global","version":"1","dependencies":{"tool":{"version":"2.0"},"broken":null},"problems":["missing package"]}"#.utf8)
        ))
        XCTAssertEqual(parsed.items.map(\.displayName), ["tool"])
        XCTAssertTrue(parsed.hasInvalidEntries)
    }

    func testNPMKeepsValidRowsWhenOneEntryHasIncompleteMetadata() throws {
        let json = #"{"dependencies":{"tool":{"version":"2.1.0"},"legacy":{},"broken":null}}"#
        let parsed = try XCTUnwrap(AppsPackageManagerReader.parseNPM(Data(json.utf8)))
        XCTAssertEqual(parsed.items.map(\.displayName), ["legacy", "tool"])
        XCTAssertEqual(parsed.items.first(where: { $0.displayName == "legacy" })?.version, "—")
        XCTAssertEqual(parsed.items.first(where: { $0.displayName == "tool" })?.version, "2.1.0")
        XCTAssertTrue(parsed.hasInvalidEntries)
        XCTAssertEqual(parsed.missingVersions, ["legacy"])
        XCTAssertEqual(parsed.invalidEntryCount, 1)
    }

    func testNPMPartialParserSeparatesMissingVersionProblemsAndMalformedEntries() throws {
        let json = #"{"dependencies":{"corepack":{},"broken":null},"problems":["unmet dependency"]}"#
        let parsed = try XCTUnwrap(AppsPackageManagerReader.parseNPM(Data(json.utf8)))
        XCTAssertEqual(parsed.missingVersions, ["corepack"])
        XCTAssertEqual(parsed.problemCount, 1)
        XCTAssertEqual(parsed.invalidEntryCount, 1)
        XCTAssertEqual(parsed.items.first(where: { $0.displayName == "corepack" })?.version, "—")
    }

    func testNPMMissingVersionAloneKeepsTheCatalogComplete() throws {
        let parsed = try XCTUnwrap(AppsPackageManagerReader.parseNPM(
            Data(#"{"dependencies":{"@google/gemini-cli":{"version":"0.65.0"},"corepack":{}}}"#.utf8)
        ))
        XCTAssertEqual(parsed.items.map(\.displayName), ["@google/gemini-cli", "corepack"])
        XCTAssertEqual(parsed.missingVersions, ["corepack"])
        XCTAssertFalse(parsed.hasInvalidEntries)

        let reader = AppsPackageManagerReader(
            isTestMode: false,
            brewExecutable: URL(fileURLWithPath: "/mock/brew"),
            npmExecutable: URL(fileURLWithPath: "/mock/npm"),
            resolveExecutables: false,
            commandRunner: { executable, _, _, _, _ in
                executable.lastPathComponent == "brew" ? .success(Self.brewJSON)
                    : .success(#"{"dependencies":{"@google/gemini-cli":{"version":"0.65.0"},"corepack":{}}}"#)
            }
        )
        let result = reader.scan(applicationItems: [app()])
        let issue = try XCTUnwrap(result.issues.first { $0.kind == .npmGlobal })
        XCTAssertEqual(issue.message, "apps.error.npmVersionUnknown")
        XCTAssertFalse(issue.meansInventoryMayBeIncomplete)
        XCTAssertEqual(result.items.first { $0.managerIdentifier == "corepack" }?.version, "—")
        XCTAssertTrue(result.items.contains { $0.kind == .homebrewFormula })
        XCTAssertTrue(result.items.contains { $0.kind == .macOSApplication })
    }

    func testNPMNonzeroExitWithValidJSONKeepsRowsAndMarksSourceUnavailable() {
        let reader = AppsPackageManagerReader(
            isTestMode: false,
            brewExecutable: URL(fileURLWithPath: "/mock/brew"),
            npmExecutable: URL(fileURLWithPath: "/mock/npm"),
            resolveExecutables: false,
            commandRunner: { executable, _, _, _, _ in
                executable.lastPathComponent == "brew"
                    ? .success(Self.brewJSON)
                    : AppsCommandOutput(data: Data(#"{"dependencies":{"tool":{"version":"2.0"}}}"#.utf8), status: 1, failure: nil)
            }
        )
        let result = reader.scan(applicationItems: [app()])
        XCTAssertTrue(result.items.contains { $0.kind == .macOSApplication })
        XCTAssertEqual(result.items.filter { $0.kind == .npmGlobal }.map(\.version), ["2.0"])
        let npmIssue = try! XCTUnwrap(result.issues.first { $0.kind == .npmGlobal })
        XCTAssertEqual(npmIssue.message, "apps.error.managerPartial")
        XCTAssertEqual(npmIssue.npmPartialReasons, [.nonzeroExit(1)])
        XCTAssertFalse(result.issues.contains { $0.kind == .homebrewFormula || $0.kind == .homebrewCask })
    }

    func testNPMRetryReadsOnlyNPMAndLeavesHomebrewForSeparateInventoryRefresh() {
        let reader = AppsPackageManagerReader(
            isTestMode: false,
            brewExecutable: URL(fileURLWithPath: "/mock/brew"),
            npmExecutable: URL(fileURLWithPath: "/mock/npm"),
            resolveExecutables: false,
            commandRunner: { executable, arguments, _, _, _ in
                XCTAssertEqual(executable.lastPathComponent, "npm")
                XCTAssertEqual(Array(arguments.prefix(3)), ["ls", "-g", "--depth=0"])
                return .success(#"{"dependencies":{"tool":{"version":"2.0"}}}"#)
            }
        )
        let result = reader.scan(applicationItems: [app()], includeHomebrew: false, includeNPM: true)
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertTrue(result.items.contains { $0.kind == .macOSApplication })
        XCTAssertEqual(result.items.filter { $0.kind == .npmGlobal }.map(\.displayName), ["tool"])
        XCTAssertFalse(result.items.contains { $0.kind == .homebrewFormula || $0.kind == .homebrewCask })
    }

    func testNPMRootOnlyEmptySuccessDoesNotInventAnErrorOrEraseOtherSources() {
        let reader = AppsPackageManagerReader(
            isTestMode: false,
            brewExecutable: URL(fileURLWithPath: "/mock/brew"),
            npmExecutable: URL(fileURLWithPath: "/mock/npm"),
            resolveExecutables: false,
            commandRunner: { executable, _, _, _, _ in
                executable.lastPathComponent == "brew"
                    ? .success(Self.brewJSON)
                    : .success(#"{"name":"global","version":"1.0.0","path":"/prefix"}"#)
            }
        )
        let result = reader.scan(applicationItems: [app()])
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertTrue(result.items.contains { $0.kind == .macOSApplication })
        XCTAssertTrue(result.items.contains { $0.kind == .homebrewFormula })
        XCTAssertFalse(result.items.contains { $0.kind == .npmGlobal })
    }

    func testMissingManagersProduceIssuesInsteadOfEmptyInventory() {
        let reader = AppsPackageManagerReader(isTestMode: false, resolveExecutables: false,
                                              commandRunner: { _, _, _, _, _ in XCTFail("No executable should run"); return .success("{}") })
        let result = reader.scan(applicationItems: [app()])
        XCTAssertEqual(result.items.map(\.bundleIdentifier), ["com.example.editor"])
        XCTAssertEqual(Set(result.issues.compactMap(\.kind)), [.homebrewFormula, .homebrewCask, .npmGlobal])
        XCTAssertEqual(result.issues.count, 3)
    }

    func testSyntheticModeNeverResolvesOrRunsRealPackageManagers() {
        let reader = AppsPackageManagerReader(
            isTestMode: true,
            brewExecutable: URL(fileURLWithPath: "/must-not-use/brew"),
            npmExecutable: URL(fileURLWithPath: "/must-not-use/npm"),
            commandRunner: { _, _, _, _, _ in XCTFail("Synthetic test mode called a real command"); return .success("{}") }
        )
        let result = reader.scan()
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertEqual(Set(result.items.map(\.kind)), [.homebrewFormula, .homebrewCask, .npmGlobal])
        XCTAssertTrue(result.items.allSatisfy { $0.path.hasPrefix("package://") })
    }

    func testInvalidHomebrewJSONAndFailedCommandsAreWarningsNotMissingEntries() {
        let reader = AppsPackageManagerReader(
            isTestMode: false,
            brewExecutable: URL(fileURLWithPath: "/mock/brew"),
            npmExecutable: URL(fileURLWithPath: "/mock/npm"),
            resolveExecutables: false,
            commandRunner: { executable, _, _, _, _ in
                if executable.lastPathComponent == "brew" { return .success("{bad json") }
                return AppsCommandOutput(data: Data(), status: 127, failure: .launch)
            }
        )
        let result = reader.scan()
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.issues.count, 3)
        XCTAssertTrue(result.issues.allSatisfy { $0.message == "apps.error.managerInvalid" || $0.message == "apps.error.managerFailed" })
    }

    func testTimeoutAndPartialNPMInventoryKeepReadableRowsAndMarkSource() {
        let reader = AppsPackageManagerReader(
            isTestMode: false,
            brewExecutable: URL(fileURLWithPath: "/mock/brew"),
            npmExecutable: URL(fileURLWithPath: "/mock/npm"),
            resolveExecutables: false,
            commandRunner: { executable, _, _, _, _ in
                if executable.lastPathComponent == "brew" {
                    return AppsCommandOutput(data: Data(), status: nil, failure: .timeout)
                }
                return AppsCommandOutput(data: Data(#"{"dependencies":{"tool":{"version":"1.0"}}}"#.utf8), status: 1, failure: nil)
            }
        )
        let result = reader.scan()
        XCTAssertEqual(result.items.map(\.displayName), ["tool"])
        XCTAssertTrue(result.issues.contains { $0.kind == .homebrewFormula && $0.message == "apps.error.managerTimeout" })
        XCTAssertTrue(result.issues.contains { $0.kind == .npmGlobal && $0.message == "apps.error.managerPartial" })
    }

    func testProcessRunnerBoundsOutputAndEnforcesTimeout() {
        let large = AppsPackageManagerReader.run(
            executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: [String(repeating: "x", count: 100_000)],
            timeout: 2, maxOutputBytes: 128, environment: [:]
        )
        XCTAssertEqual(large.failure, .outputLimit)

        let timeout = AppsPackageManagerReader.run(
            executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["2"],
            timeout: 0.05, maxOutputBytes: 1024, environment: [:]
        )
        XCTAssertEqual(timeout.failure, .timeout)
    }
}
