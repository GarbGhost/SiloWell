import XCTest
@testable import TactraApp

final class AppsBackupTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_700_000_000)

    private func item(_ name: String = "Editor", id: String = "test.editor", version: String = "1") -> AppsInventoryItem {
        AppsInventoryItem(path: "/synthetic/Private Name/\(name).app", bundleIdentifier: id,
                          displayName: name, version: version, sourcePath: "/synthetic/Private Name")
    }

    private func document(_ items: [AppsInventoryItem]) throws -> AppsBackupDocument {
        try AppsBackupCodec.document(items: items, date: date)
    }

    private func statuses(_ saved: [AppsInventoryItem], _ current: [AppsInventoryItem]) throws -> [AppsBackupStatus] {
        AppsBackupMatcher.compare(try document(saved), with: current).map(\.status)
    }

    func testRoundTripAndPortableFields() throws {
        let original = try document([item()])
        let data = try AppsBackupCodec.encode(original)
        XCTAssertEqual(try AppsBackupCodec.decode(data), original)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["schemaVersion", "createdAt", "applications"])
        XCTAssertEqual(json["schemaVersion"] as? Int, 2)
        let entries = try XCTUnwrap(json["applications"] as? [[String: Any]])
        XCTAssertEqual(Set(entries[0].keys), ["name", "bundleIdentifier", "version", "kind"])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("/synthetic"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Private Name"))
    }

    func testEmptyListRoundTrip() throws {
        let empty = try document([])
        XCTAssertEqual(try AppsBackupCodec.decode(AppsBackupCodec.encode(empty)), empty)
        XCTAssertTrue(AppsBackupMatcher.compare(empty, with: []).isEmpty)
    }

    func testTwelveSavedAppsComparedWithTenInstalledAppsAcrossTwoReturnCycles() throws {
        let saved = (1...12).map { index in
            item("Saved app \(index)", id: "test.saved.\(index)")
        }
        let installed = (1...10).map { index in
            item("Installed app \(index)", id: "test.saved.\(index)")
        }
        let backup = try document(saved)
        let encoded = try AppsBackupCodec.encode(backup)
        let imported = try AppsBackupCodec.decode(encoded)
        var navigation = AppsBackupNavigationState()

        for _ in 0..<2 {
            navigation.showComparison(imported)
            XCTAssertTrue(navigation.isComparing)
            let rows = AppsBackupMatcher.compare(try XCTUnwrap(navigation.comparisonDocument), with: installed)
            XCTAssertEqual(rows.count, 12)
            XCTAssertEqual(rows.filter { $0.status == .installed }.count, 10)
            XCTAssertEqual(rows.filter { $0.status == .missing }.count, 2)

            navigation.select(.packages)
            XCTAssertEqual(navigation.section, .packages)
            XCTAssertFalse(navigation.isComparing)
            navigation.select(.macOS)
            XCTAssertEqual(navigation.comparisonDocument, imported)
            XCTAssertEqual(navigation.comparisonDocument, imported, "Switching tabs must retain the imported backup.")
            navigation.select(.comparison)
        }
    }

    func testRepeatedImportCompareBackCycleReturnsToInventoryEachTime() throws {
        let firstBackup = try document([item("First editor", id: "test.first")])
        let secondBackup = try document([item("Second editor", id: "test.second")])
        var navigation = AppsBackupNavigationState()

        navigation.showComparison(firstBackup)
        XCTAssertTrue(navigation.isComparing)
        XCTAssertEqual(navigation.comparisonDocument, firstBackup)
        XCTAssertEqual(AppsBackupMatcher.compare(firstBackup, with: [item()]).map(\.status), [.missing])
        navigation.select(.macOS)
        XCTAssertFalse(navigation.isComparing)
        XCTAssertEqual(navigation.comparisonDocument, firstBackup)

        navigation.showComparison(secondBackup)
        XCTAssertTrue(navigation.isComparing)
        XCTAssertEqual(navigation.comparisonDocument, secondBackup)
        XCTAssertEqual(AppsBackupMatcher.compare(secondBackup, with: [item()]).map(\.status), [.missing])
        navigation.select(.macOS)
        XCTAssertFalse(navigation.isComparing)
        XCTAssertEqual(navigation.comparisonDocument, secondBackup)
        navigation.select(.comparison)
        XCTAssertTrue(navigation.isComparing)
    }

    func testThreeWaySectionSwitchingRetainsImportedBackup() throws {
        let imported = try document([item("Example")])
        var navigation = AppsBackupNavigationState()
        XCTAssertEqual(navigation.section, .macOS)
        navigation.select(.packages)
        XCTAssertEqual(navigation.section, .packages)
        navigation.select(.comparison)
        XCTAssertNil(navigation.comparisonDocument, "Comparison is unavailable before import.")
        navigation.showComparison(imported)
        XCTAssertEqual(navigation.section, .comparison)
        navigation.select(.macOS)
        XCTAssertEqual(navigation.comparisonDocument, imported)
        navigation.select(.packages)
        navigation.select(.comparison)
        XCTAssertTrue(navigation.isComparing)
    }

    func testUnicodeNormalizationEmojiAndLongName() throws {
        let name = "Планировщик 🎧 Cafe\u{301} " + String(repeating: "Я", count: 400)
        let decoded = try AppsBackupCodec.decode(AppsBackupCodec.encode(document([item(name)])))
        XCTAssertEqual(decoded.applications[0].name, name.precomposedStringWithCanonicalMapping)
        XCTAssertTrue(decoded.applications[0].name.contains("Café"))
    }

    func testMissingIdentifierRoundTripAndNameOnlyReview() throws {
        let saved = item(id: "")
        let decoded = try AppsBackupCodec.decode(AppsBackupCodec.encode(document([saved])))
        XCTAssertNil(decoded.applications[0].bundleIdentifier)
        XCTAssertEqual(AppsBackupMatcher.compare(decoded, with: [item()])[0].status, .review)
        XCTAssertEqual(AppsBackupMatcher.compare(decoded, with: [])[0].status, .missing)
    }

    func testInstalledUsesIdentifierEvenWhenNameChanges() throws {
        XCTAssertEqual(try statuses([item()], [item("Renamed")]), [.installed])
    }

    func testMissing() throws { XCTAssertEqual(try statuses([item()], []), [.missing]) }

    func testDifferentVersion() throws {
        XCTAssertEqual(try statuses([item()], [item(version: "2")]), [.differentVersion])
    }

    func testSameNameDifferentIdentifierRequiresReview() throws {
        XCTAssertEqual(try statuses([item()], [item(id: "test.other")]), [.review])
    }

    func testDuplicateSavedIdentifiersRemainVisibleAndRequireReview() throws {
        let decoded = try AppsBackupCodec.decode(AppsBackupCodec.encode(document([item(), item("Other", id: "TEST.EDITOR")])))
        XCTAssertEqual(decoded.applications.count, 2)
        XCTAssertEqual(AppsBackupMatcher.compare(decoded, with: [item()]).map(\.status), [.review, .review])
    }

    func testDuplicateInstalledIdentifiersRequireReview() throws {
        XCTAssertEqual(try statuses([item()], [item(), item("Copy", version: "2")]), [.review])
    }

    func testTwoStrataCopiesRemainAmbiguousWithSeparateVersionsAndLocations() throws {
        let copies = [
            AppsInventoryItem(path: "/sandbox/Applications/Strata.app", bundleIdentifier: "dev.strata.app",
                              displayName: "Strata", version: "0.1.0", sourcePath: "/sandbox/Applications"),
            AppsInventoryItem(path: "/sandbox/UserApplications/Strata.app", bundleIdentifier: "dev.strata.app",
                              displayName: "Strata", version: "0.7.5", sourcePath: "/sandbox/UserApplications")
        ]
        let backup = try document(copies)
        XCTAssertEqual(backup.applications.count, 2)
        let json = String(decoding: try AppsBackupCodec.encode(backup), as: UTF8.self)
        XCTAssertFalse(json.contains("/sandbox/"), "Portable backup must not contain installed paths.")

        let comparison = AppsBackupMatcher.compare(backup, with: copies)
        XCTAssertEqual(comparison.map(\.status), [.review, .review])
        XCTAssertEqual(comparison[0].installedCopies.map(\.version), ["0.1.0", "0.7.5"])
        XCTAssertEqual(Set(comparison[0].installedCopies.map(\.path)), Set(copies.map(\.path)))
        XCTAssertEqual(comparison[1].installedCopies, comparison[0].installedCopies)
    }

    func testTwoStrataCopiesRemainSeparateAndReviewableInLegacyV1Backup() throws {
        let copies = [
            AppsInventoryItem(path: "/sandbox/Applications/Strata.app", bundleIdentifier: "dev.strata.app",
                              displayName: "Strata", version: "0.1.0", sourcePath: "/sandbox/Applications"),
            AppsInventoryItem(path: "/sandbox/UserApplications/Strata.app", bundleIdentifier: "dev.strata.app",
                              displayName: "Strata", version: "0.7.5", sourcePath: "/sandbox/UserApplications")
        ]
        let modern = try document(copies)
        let legacy = AppsBackupDocument(schemaVersion: 1, createdAt: date, applications: modern.applications.map {
            AppsBackupEntry(name: $0.name, bundleIdentifier: $0.bundleIdentifier, version: $0.version)
        })
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoded = try AppsBackupCodec.decode(encoder.encode(legacy))

        XCTAssertEqual(decoded.applications.count, 2)
        XCTAssertEqual(Set(decoded.applications.map(\.version)), ["0.1.0", "0.7.5"])
        XCTAssertEqual(AppsBackupMatcher.compare(decoded, with: copies).map(\.status), [.review, .review])
    }

    func testUnknownVersionRequiresReview() throws {
        XCTAssertEqual(try statuses([item(version: "—")], [item(version: "—")]), [.review])
    }

    func testMalformedEmptyAndWrongTypes() {
        for json in ["", "{", "[]", "null", "{\"schemaVersion\":1}",
                     "{\"schemaVersion\":1,\"createdAt\":\"2023-11-14T22:13:20Z\",\"applications\":[{\"name\":4,\"version\":\"1\"}]}"] {
            XCTAssertThrowsError(try AppsBackupCodec.decode(Data(json.utf8)))
        }
    }

    func testUnsupportedVersion() throws {
        let invalid = AppsBackupDocument(schemaVersion: 3, createdAt: date, applications: [])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        XCTAssertThrowsError(try AppsBackupCodec.decode(encoder.encode(invalid))) {
            XCTAssertEqual($0 as? AppsBackupError, .unsupported)
        }
    }

    func testByteAndEntryLimits() throws {
        XCTAssertThrowsError(try AppsBackupCodec.decode(Data(repeating: 32, count: AppsBackupCodec.maxBytes + 1))) {
            XCTAssertEqual($0 as? AppsBackupError, .tooLarge)
        }
        XCTAssertThrowsError(try document(Array(repeating: item(), count: AppsBackupCodec.maxEntries + 1)))
    }

    func testStringLimitsAndControls() {
        for value in ["", "  ", "bad\u{0000}name", String(repeating: "Я", count: 1025)] {
            XCTAssertThrowsError(try document([item(value)]))
        }
    }

    func testDeterministicSorting() throws {
        let items = [item("Я"), item("A", id: "test.z"), item("A", id: "test.a", version: "2"), item("A", id: "test.a")]
        XCTAssertEqual(try AppsBackupCodec.encode(document(items)), try AppsBackupCodec.encode(document(items.reversed())))
        XCTAssertEqual(try document(items).applications.map(\.version), ["1", "2", "1", "1"])
    }

    func testRepeatedImportReplacesSnapshotAndComparisonRefreshes() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-repeat")
        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        let url = root.appendingPathComponent("backup.json")
        try store.write(document([item()]), to: url)
        var loaded = try store.read(from: url)
        XCTAssertEqual(AppsBackupMatcher.compare(loaded, with: []).map(\.status), [.missing])
        XCTAssertEqual(AppsBackupMatcher.compare(loaded, with: [item()]).map(\.status), [.installed])
        try store.write(document([]), to: url)
        loaded = try store.read(from: url)
        XCTAssertTrue(loaded.applications.isEmpty)
    }

    func testTestModeRejectsOutsidePathsBeforeReadOrWrite() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-safe")
        let outside = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-outside")
        let url = outside.appendingPathComponent("must-not-exist.json")
        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        XCTAssertThrowsError(try store.read(from: url))
        XCTAssertThrowsError(try store.write(document([]), to: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertThrowsError(try AppsBackupFileStore(isTestMode: true, sandboxRoot: nil).validate(root.appendingPathComponent("x")))
        XCTAssertThrowsError(try store.validate(URL(fileURLWithPath: root.path + "-sibling/x.json")))
        XCTAssertThrowsError(try store.validate(URL(string: "https://example.invalid/file.json")!))
    }

    func testTestModeRejectsSymlinkAndTraversal() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-links")
        let outside = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-target")
        let link = root.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        XCTAssertThrowsError(try store.write(document([]), to: link.appendingPathComponent("backup.json")))
        XCTAssertThrowsError(try store.validate(URL(fileURLWithPath: root.path + "/../escape.json")))
        XCTAssertThrowsError(try AppsBackupFileStore(isTestMode: true, sandboxRoot: link).validate(link.appendingPathComponent("x")))
    }

    func testFileSizeBoundAndDirectoryRejection() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-backup-size")
        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        let file = root.appendingPathComponent("large.json")
        try Data(repeating: 32, count: AppsBackupCodec.maxBytes + 1).write(to: file)
        XCTAssertThrowsError(try store.read(from: file)) { XCTAssertEqual($0 as? AppsBackupError, .tooLarge) }
        XCTAssertThrowsError(try store.read(from: root))
    }

    func testUnknownJSONPathFieldsAreIgnoredNotAccessed() throws {
        let json = """
        {"schemaVersion":1,"createdAt":"2023-11-14T22:13:20Z","path":"/never/read/this",
        "applications":[{"name":"$(do-not-execute)","version":"1","path":"/never/read/this"}]}
        """
        let loaded = try AppsBackupCodec.decode(Data(json.utf8))
        XCTAssertEqual(loaded.applications.first?.name, "$(do-not-execute)")
        XCTAssertFalse(String(decoding: try AppsBackupCodec.encode(loaded), as: UTF8.self).contains("/never/read"))
    }

    func testVersionOneBackupImportsAndComparesAsBefore() throws {
        let json = """
        {"schemaVersion":1,"createdAt":"2023-11-14T22:13:20Z","applications":[
          {"name":"Editor","bundleIdentifier":"test.editor","version":"1"},
          {"name":"Legacy Name Only","version":"2"}]}
        """
        let legacy = try AppsBackupCodec.decode(Data(json.utf8))
        XCTAssertEqual(legacy.schemaVersion, 1)
        XCTAssertEqual(legacy.applications.count, 2)
        XCTAssertEqual(AppsBackupMatcher.compare(legacy, with: [item(), item("Legacy Name Only", id: "test.other")]).map(\.status), [.installed, .review])
        XCTAssertEqual(try AppsBackupCodec.decode(AppsBackupCodec.encode(legacy)), legacy)
    }

    func testVersionTwoPackageIdentityAndUnavailableManagerAreNotReportedMissing() throws {
        let package = AppsInventoryItem(path: "package://homebrewCask/homebrew:cask:editor",
                                        bundleIdentifier: "", displayName: "Editor Cask", version: "4.2",
                                        sourcePath: "Homebrew Cask", kind: .homebrewCask,
                                        managerIdentifier: "homebrew:cask:editor", installationManager: .homebrewCask)
        let backup = try document([package])
        XCTAssertEqual(backup.schemaVersion, 2)
        XCTAssertEqual(AppsBackupMatcher.compare(backup, with: [package]).map(\.status), [.installed])
        XCTAssertEqual(AppsBackupMatcher.compare(backup, with: [], issues: [
            AppsInventoryIssue(path: "", message: "apps.error.managerMissing", kind: .homebrewCask)
        ]).map(\.status), [.review])
        XCTAssertEqual(AppsBackupMatcher.compare(backup, with: []).map(\.status), [.missing])
    }

    func testExportOmitsBundledMacAppsButKeepsUserInstalledAppleAppsAndPackages() throws {
        let safari = AppsInventoryItem(path: "/Applications/Safari.app", bundleIdentifier: "com.apple.Safari",
                                       displayName: "Safari", version: "1", sourcePath: "/Applications")
        let messages = AppsInventoryItem(path: "/Applications/Messages.app", bundleIdentifier: "com.apple.iChat",
                                         displayName: "Messages", version: "1", sourcePath: "/Applications")
        let xcode = AppsInventoryItem(path: "/Applications/Xcode.app", bundleIdentifier: "com.apple.dt.Xcode",
                                      displayName: "Xcode", version: "16", sourcePath: "/Applications")
        let pages = AppsInventoryItem(path: "/Applications/Pages.app", bundleIdentifier: "com.apple.iWork.Pages",
                                      displayName: "Pages", version: "14", sourcePath: "/Applications")
        let thirdParty = item("Editor", id: "com.vendor.editor")
        let safariWebApp = AppsInventoryItem(path: "/Applications/AI Studio.app",
                                             bundleIdentifier: "com.apple.Safari.WebApp.user-created",
                                             displayName: "AI Studio", version: "1", sourcePath: "/Applications")
        let package = AppsInventoryItem(path: "package://npm/example", bundleIdentifier: "", displayName: "example",
                                        version: "2", sourcePath: "npm", kind: .npmGlobal,
                                        managerIdentifier: "example", installationManager: .npmGlobal)

        let exported = try document([safari, messages, xcode, pages, thirdParty, safariWebApp, package])

        XCTAssertEqual(Set(exported.applications.compactMap(\.bundleIdentifier)),
                       ["com.apple.dt.Xcode", "com.apple.iWork.Pages", "com.apple.Safari.WebApp.user-created", "com.vendor.editor"])
        XCTAssertTrue(exported.applications.contains { $0.managerIdentifier == "example" })
    }

    func testImportedV1AndV2ComparisonHidesBuiltInsWithoutMutatingDocuments() throws {
        let safari = AppsBackupEntry(name: "Safari", bundleIdentifier: "com.apple.Safari", version: "1")
        let xcodeV1 = AppsBackupEntry(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", version: "16")
        let legacy = AppsBackupDocument(schemaVersion: 1, createdAt: date, applications: [safari, xcodeV1])
        XCTAssertEqual(legacy.applications.count, 2)
        XCTAssertEqual(AppsBackupMatcher.compare(legacy, with: []).map(\.entry.name), ["Xcode"])

        let modern = try AppsBackupCodec.decode(Data("""
        {"schemaVersion":2,"createdAt":"2023-11-14T22:13:20Z","applications":[
          {"name":"Safari","bundleIdentifier":"com.apple.Safari","version":"1","kind":"macOSApplication"},
          {"name":"Pages","bundleIdentifier":"com.apple.iWork.Pages","version":"14","kind":"macOSApplication"},
          {"name":"npm package","version":"2","kind":"npmGlobal","managerIdentifier":"npm-package"}]}
        """.utf8))
        XCTAssertEqual(modern.applications.count, 3)
        XCTAssertEqual(AppsBackupMatcher.compare(modern, with: []).map(\.entry.name), ["Pages", "npm package"])
    }

    func testSystemRootIsExcludedButApplicationFolderIsNotExcludedAsAWhole() {
        XCTAssertTrue(AppsSystemApplicationPolicy.shouldExclude(path: "/System/Applications/Mail.app", bundleIdentifier: "com.apple.mail"))
        XCTAssertTrue(AppsSystemApplicationPolicy.shouldExclude(path: "/Applications/Mail.app", bundleIdentifier: "com.apple.mail"))
        XCTAssertTrue(AppsSystemApplicationPolicy.shouldExclude(path: "/Applications/Messages.app", bundleIdentifier: "com.apple.iChat"))
        XCTAssertFalse(AppsSystemApplicationPolicy.shouldExclude(path: "/Applications/Xcode.app", bundleIdentifier: "com.apple.dt.Xcode"))
        XCTAssertFalse(AppsSystemApplicationPolicy.shouldExclude(path: "/Applications/Pages.app", bundleIdentifier: "com.apple.iWork.Pages"))
        XCTAssertFalse(AppsSystemApplicationPolicy.shouldExclude(path: "/Applications/Editor.app", bundleIdentifier: "com.vendor.editor"))
        XCTAssertFalse(AppsSystemApplicationPolicy.shouldExclude(path: "/Applications/Unclassified Apple.app", bundleIdentifier: "com.apple.user-installed"))
        XCTAssertFalse(AppsSystemApplicationPolicy.shouldExclude(path: "/Applications/Safari Web App.app", bundleIdentifier: "com.apple.Safari.WebApp.user-created"))
        XCTAssertFalse(AppsSystemApplicationPolicy.shouldExclude(path: "/Applications/Final Cut Pro.app", bundleIdentifier: "com.apple.FinalCut"))
    }
}
