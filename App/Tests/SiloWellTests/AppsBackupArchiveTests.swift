import Foundation
import XCTest
@testable import SiloWellApp

final class AppsBackupArchiveTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_700_000_000)

    private func app(_ name: String, id: String, version: String = "1", linkedCask: String? = nil) -> AppsInventoryItem {
        AppsInventoryItem(path: "/Applications/\(name).app", bundleIdentifier: id, displayName: name,
                          version: version, sourcePath: "/Applications", managerIdentifier: linkedCask,
                          installationManager: linkedCask == nil ? nil : .homebrewCask,
                          caskReceiptVerification: linkedCask == nil ? nil : .verified,
                          installationManagerName: linkedCask == nil ? nil : name + " Cask",
                          installationManagerVersion: linkedCask == nil ? nil : "2.0")
    }

    private func cask(_ id: String, name: String, version: String = "1") -> AppsInventoryItem {
        AppsInventoryItem(path: "package://cask/\(id)", bundleIdentifier: "", displayName: name,
                          version: version, sourcePath: "Homebrew", kind: .homebrewCask,
                          managerIdentifier: "homebrew:cask:\(id)", installationManager: .homebrewCask)
    }

    private func formula(_ id: String, version: String = "1") -> AppsInventoryItem {
        AppsInventoryItem(path: "package://formula/\(id)", bundleIdentifier: "", displayName: id,
                          version: version, sourcePath: "Homebrew", kind: .homebrewFormula,
                          managerIdentifier: id, installationManager: .homebrewFormula)
    }

    private func writeArchive(_ items: [AppsInventoryItem], in directory: URL, name: String = "backup.zip") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try AppsBackupArchiveCodec.write(items: items, date: date, to: url)
        return url
    }

    func testZipContainsOnlyManifestAndBrewfileWithSupportedInventory() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-zip")
        let linked = (1...5).map { app("App\($0)", id: "test.app\($0)", linkedCask: "homebrew:cask:homebrew/cask/app\($0)") }
        let fonts = [cask("homebrew/cask/font-one", name: "Font One"), cask("homebrew/cask/font-two", name: "Font Two")]
        let npm = AppsInventoryItem(path: "package://npm/legacy", bundleIdentifier: "", displayName: "npm legacy",
                                    version: "1", sourcePath: "npm", kind: .npmGlobal,
                                    managerIdentifier: "legacy", installationManager: .npmGlobal)
        let allItems = linked + fonts + [formula("homebrew/core/git"), formula("tools/tap/formatter"), npm]
        let archive = try writeArchive(allItems, in: root)
        let listing = try run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-Z1", archive.path])
        XCTAssertEqual(Set(listing.split(separator: "\n").map(String.init)), ["Brewfile", "manifest.json"])

        let manifestData = try AppsBackupArchiveCodec.encodeManifest(try AppsBackupArchiveCodec.manifest(items: allItems, date: date))
        let manifestText = String(decoding: manifestData, as: UTF8.self)
        XCTAssertFalse(manifestText.localizedCaseInsensitiveContains("npm"))
        XCTAssertFalse(manifestText.contains("/Applications/"))
        XCTAssertFalse(manifestText.contains("Homebrew"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        XCTAssertEqual((manifest["applications"] as? [[String: Any]])?.count, 5)
        XCTAssertEqual((manifest["casks"] as? [[String: Any]])?.count, 7)
        XCTAssertEqual((manifest["formulae"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(manifest["taps"] as? [String], ["tools/tap"])
        let appRecord = try XCTUnwrap((manifest["applications"] as? [[String: Any]])?.first)
        XCTAssertEqual(appRecord["caskLinkEvidence"] as? String, "bundle-id+artifact+verified-receipt")
        XCTAssertEqual(appRecord["relativePath"] as? String, "App1.app")

        let brewfile = String(decoding: try extract("Brewfile", from: archive), as: UTF8.self)
        XCTAssertEqual(Set(brewfile.split(separator: "\n").map(String.init)).count, 10) // one tap, two formulae, seven casks
        XCTAssertFalse(brewfile.localizedCaseInsensitiveContains("npm"))
        XCTAssertTrue(brewfile.split(separator: "\n").allSatisfy { $0.hasPrefix("tap ") || $0.hasPrefix("brew ") || $0.hasPrefix("cask ") })

        let imported = try AppsBackupArchiveCodec.read(from: archive)
        XCTAssertEqual(imported.applications.filter { $0.kind == .macOSApplication }.count, 5)
        XCTAssertEqual(imported.applications.filter { $0.kind == .homebrewCask }.count, 7)
        XCTAssertEqual(imported.applications.filter { $0.kind == .homebrewFormula }.count, 2)
        XCTAssertFalse(imported.applications.contains { $0.kind == .npmGlobal })
        XCTAssertTrue(AppsBackupMatcher.compare(imported, with: allItems).allSatisfy { $0.status == .installed },
                      "Linked Casks must match the app's verified installation provenance instead of appearing twice or missing.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Brewfile").path),
                       "Import/export staging must not extract archive members into the selected folder.")
    }

    func testLegacyJSONWithNPMIsReadableButNPMDoesNotCompareOrProduceCommands() throws {
        let json = #"{"schemaVersion":2,"createdAt":"2023-11-14T22:13:20Z","applications":[{"name":"Pages","bundleIdentifier":"com.example.pages","version":"1","kind":"macOSApplication"},{"name":"git","bundleIdentifier":null,"version":"2","kind":"homebrewFormula","managerIdentifier":"git","installationManager":"homebrewFormula"},{"name":"legacy npm","bundleIdentifier":null,"version":"3","kind":"npmGlobal","managerIdentifier":"tool","installationManager":"npmGlobal"}]}"#
        let document = try AppsBackupCodec.decode(Data(json.utf8))
        XCTAssertEqual(document.applications.count, 3)
        XCTAssertEqual(AppsBackupMatcher.compare(document, with: []).map(\.entry.name), ["Pages", "git"])
        let npmEntry = try XCTUnwrap(document.applications.first { $0.kind == .npmGlobal })
        XCTAssertNil(AppsRestorePlanner.command(for: npmEntry))
        XCTAssertEqual(AppsBackupImport(document: document, fileName: "old.json").skippedLegacyNPMCount, 1)
        let newManifest = try AppsBackupArchiveCodec.manifest(items: [
            AppsInventoryItem(path: "/Applications/Pages.app", bundleIdentifier: "com.example.pages", displayName: "Pages", version: "1", sourcePath: "/Applications"),
            formula("git"),
            AppsInventoryItem(path: "package://npm/tool", bundleIdentifier: "", displayName: "tool", version: "1", sourcePath: "npm", kind: .npmGlobal, managerIdentifier: "tool", installationManager: .npmGlobal)
        ], date: date)
        XCTAssertFalse(String(decoding: try AppsBackupArchiveCodec.encodeManifest(newManifest), as: UTF8.self).localizedCaseInsensitiveContains("npm"))
    }

    func testNewArchiveRoundTripKeepsIndependentDuplicateBundleRecords() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-duplicates")
        let strata = [app("Strata", id: "dev.strata.app", version: "0.1.0"),
                      app("Strata", id: "dev.strata.app", version: "0.7.5")]
        let archive = try writeArchive(strata, in: root)
        let document = try AppsBackupArchiveCodec.read(from: archive)
        XCTAssertEqual(document.applications.filter { $0.bundleIdentifier == "dev.strata.app" }.count, 2)
        XCTAssertEqual(AppsBackupMatcher.compare(document, with: strata).map(\.status), [.review, .review])
    }

    func testAppOnlyExportWorksWithoutHomebrewInventory() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-no-brew")
        let archive = root.appendingPathComponent("new-backup.zip")
        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        try store.writeArchive(items: [app("Manual", id: "test.manual")], to: archive)
        let imported = try store.readBackup(from: archive)
        XCTAssertEqual(imported.applications.map(\.name), ["Manual"])
        XCTAssertEqual(imported.applications.first?.relativePath, "Manual.app")
    }

    func testConfirmedReplacementPublishesTheValidatedNewArchive() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-replace")
        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        let archive = root.appendingPathComponent("backup.zip")
        try store.writeArchive(items: [app("Original", id: "test.original")], to: archive)
        let original = try Data(contentsOf: archive)

        try store.writeArchive(items: [app("Replacement", id: "test.replacement")], to: archive,
                               replacingExisting: true)

        XCTAssertNotEqual(try Data(contentsOf: archive), original)
        XCTAssertEqual(try store.readBackup(from: archive).applications.map(\.name), ["Replacement"])
    }

    func testFailedReplacementAfterStagingLeavesOriginalArchiveReadableAndUnchanged() throws {
        enum InjectedFailure: Error { case publish }
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-replace-failure")
        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        let archive = root.appendingPathComponent("backup.zip")
        try store.writeArchive(items: [app("Original", id: "test.original")], to: archive)
        let original = try Data(contentsOf: archive)

        XCTAssertThrowsError(try store.writeArchive(
            items: [app("Replacement", id: "test.replacement")], to: archive, replacingExisting: true,
            stagedArchivePublisher: { staged, destination, replacingExisting in
                XCTAssertEqual(destination, archive)
                XCTAssertTrue(replacingExisting)
                XCTAssertEqual(try AppsBackupArchiveCodec.read(from: staged).applications.map(\.name), ["Replacement"])
                throw InjectedFailure.publish
            }
        ))

        XCTAssertEqual(try Data(contentsOf: archive), original)
        XCTAssertEqual(try store.readBackup(from: archive).applications.map(\.name), ["Original"])
    }

    func testRenamedSameNamedStrataAppsStayDistinctThroughInventoryZIPAndComparison() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-strata-renamed-copies")
        func makeStrataBundle(named fileName: String, version: String) throws {
            let bundle = root.appendingPathComponent(fileName, isDirectory: true)
            let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info: [String: Any] = [
                "CFBundleIdentifier": "dev.strata.app",
                "CFBundleName": "Strata",
                "CFBundleDisplayName": "Strata",
                "CFBundleShortVersionString": version,
                "CFBundleVersion": version,
                "CFBundleExecutable": "Strata"
            ]
            let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
        }
        try makeStrataBundle(named: "Strata.app", version: "0.1.0")
        try makeStrataBundle(named: "Strata 2.app", version: "0.8.0")

        let inventory = AppsInventoryScanner.scan(roots: [root])
        XCTAssertTrue(inventory.issues.isEmpty)
        XCTAssertEqual(inventory.items.count, 2)
        XCTAssertEqual(Set(inventory.items.map(\.displayName)), ["Strata"])
        XCTAssertEqual(Set(inventory.items.map(\.bundleIdentifier)), ["dev.strata.app"])
        XCTAssertEqual(Set(inventory.items.map(\.version)), ["0.1.0", "0.8.0"])

        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        let archive = root.appendingPathComponent("strata-test.zip")
        try store.writeArchive(items: inventory.items, to: archive)
        let imported = try store.readBackup(from: archive)
        let relativePaths = Dictionary(uniqueKeysWithValues: imported.applications.map { ($0.version, $0.relativePath) })
        XCTAssertEqual(relativePaths["0.1.0"]!, "Strata.app")
        XCTAssertEqual(relativePaths["0.8.0"]!, "Strata 2.app")
        XCTAssertEqual(Set(imported.applications.map(\.bundleIdentifier)), ["dev.strata.app"])

        let comparisons = AppsBackupMatcher.compare(imported, with: inventory.items)
        XCTAssertEqual(comparisons.map(\.status), [.review, .review])
        XCTAssertTrue(comparisons.allSatisfy { $0.installedCopies.count == 2 })
        XCTAssertEqual(Set(comparisons.flatMap(\.installedCopies).map(\.path)), Set(inventory.items.map(\.path)))
    }

    func testRejectsUnsupportedBrewfileDirectiveAndInventoryMismatch() throws {
        let manifest = try AppsBackupArchiveCodec.manifest(items: [formula("homebrew/core/git")], date: date)
        let encoded = try AppsBackupArchiveCodec.encodeManifest(manifest)
        XCTAssertThrowsError(try AppsBackupArchiveCodec.decode(manifestData: encoded,
                                                               brewfileData: Data("system \"touch /tmp/unsafe\"\n".utf8)))
        XCTAssertThrowsError(try AppsBackupArchiveCodec.decode(manifestData: encoded,
                                                               brewfileData: Data("brew \"curl\"\n".utf8)))
    }

    func testRejectsCorruptJSONMalformedZipAndPathTraversal() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-invalid")
        let archive = try writeArchive([app("Manual", id: "test.manual")], in: root)
        XCTAssertThrowsError(try AppsBackupArchiveCodec.decode(manifestData: Data("{broken".utf8), brewfileData: Data()))
        let invalidRoot = root.appendingPathComponent("bad-manifest", isDirectory: true)
        try FileManager.default.createDirectory(at: invalidRoot, withIntermediateDirectories: false)
        try Data("brew \"git\"\n".utf8).write(to: invalidRoot.appendingPathComponent("Brewfile"))
        try Data("{broken".utf8).write(to: invalidRoot.appendingPathComponent("manifest.json"))
        let invalidJSONZip = root.appendingPathComponent("invalid-json.zip")
        _ = try run(URL(fileURLWithPath: "/usr/bin/zip"), ["-X", "-q", invalidJSONZip.path, "Brewfile", "manifest.json"], cwd: invalidRoot)
        XCTAssertThrowsError(try AppsBackupArchiveCodec.read(from: invalidJSONZip))
        let malformed = root.appendingPathComponent("malformed.zip")
        try Data("not zip".utf8).write(to: malformed)
        XCTAssertThrowsError(try AppsBackupArchiveCodec.read(from: malformed))

        var traversalBytes = try Data(contentsOf: archive)
        let original = Data("Brewfile".utf8), replacement = Data("../evilx".utf8)
        XCTAssertEqual(original.count, replacement.count)
        var offset = 0
        while let range = traversalBytes.range(of: original, in: offset..<traversalBytes.count) {
            traversalBytes.replaceSubrange(range, with: replacement)
            offset = range.lowerBound + replacement.count
        }
        let traversal = root.appendingPathComponent("traversal.zip")
        try traversalBytes.write(to: traversal)
        XCTAssertThrowsError(try AppsBackupArchiveCodec.read(from: traversal))
    }

    func testRejectsSymbolicLinkArchiveMember() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-symlink")
        try Data("brew \"git\"\n".utf8).write(to: root.appendingPathComponent("Brewfile"))
        try Data("{}".utf8).write(to: root.appendingPathComponent("manifest-target.json"))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("manifest.json").path,
                                                   withDestinationPath: "manifest-target.json")
        let archive = root.appendingPathComponent("symlink.zip")
        _ = try run(URL(fileURLWithPath: "/usr/bin/zip"), ["-X", "-y", "-q", archive.path, "Brewfile", "manifest.json"], cwd: root)
        XCTAssertThrowsError(try AppsBackupArchiveCodec.read(from: archive))
    }

    func testFileStoreImportsLegacyJSONAndRequiresReplacementConfirmation() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-store")
        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        let legacyURL = root.appendingPathComponent("legacy.json")
        let legacy = try AppsBackupCodec.encode(AppsBackupDocument(schemaVersion: 1, createdAt: date,
                                                                   applications: [AppsBackupEntry(name: "Manual", bundleIdentifier: "test.manual", version: "1")]))
        try legacy.write(to: legacyURL)
        XCTAssertEqual(try store.readBackup(from: legacyURL).applications.first?.name, "Manual")

        let archive = try writeArchive([app("Manual", id: "test.manual")], in: root, name: "existing.zip")
        let original = try Data(contentsOf: archive)
        XCTAssertThrowsError(try store.writeArchive(items: [app("Replacement", id: "test.replacement")], to: archive)) {
            XCTAssertEqual($0 as? AppsBackupError, .alreadyExists)
        }
        XCTAssertEqual(try Data(contentsOf: archive), original)
        XCTAssertThrowsError(try store.readBackup(from: URL(fileURLWithPath: "/outside/backup.zip")))
    }

    func testRecoveryBrewfilePreviewContainsOnlyMissingSupportedPackagesAndRequiredTap() {
        func comparison(_ id: Int, _ kind: AppsInventoryKind, _ token: String, status: AppsBackupStatus = .missing) -> AppsBackupComparison {
            let entry = AppsBackupEntry(name: token, bundleIdentifier: nil, version: "1", kind: kind,
                                        managerIdentifier: token, installationManager: kind)
            return AppsBackupComparison(id: id, entry: entry, status: status, installedVersions: [], installedCopies: [])
        }
        let rows = [comparison(1, .homebrewFormula, "tools/repo/formatter"),
                    comparison(2, .homebrewCask, "homebrew:cask:vendor/app"),
                    comparison(3, .homebrewFormula, "homebrew/core/git", status: .installed),
                    comparison(4, .npmGlobal, "unsafe legacy", status: .missing)]
        XCTAssertEqual(AppsRestorePlanner.brewfilePreview(for: rows, taps: ["tools/repo", "unused/tap"]),
                       "tap \"tools/repo\"\nbrew \"tools/repo/formatter\"\ncask \"vendor/app\"")
    }

    private func extract(_ member: String, from archive: URL) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", archive.path, member]
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return data
    }

    @discardableResult
    private func run(_ executable: URL, _ arguments: [String], cwd: URL? = nil) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = executable; process.arguments = arguments; process.currentDirectoryURL = cwd
        process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AppsBackupError.io }
        return String(decoding: data, as: UTF8.self)
    }
}
