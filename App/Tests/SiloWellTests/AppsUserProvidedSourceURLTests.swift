import XCTest
@testable import SiloWellApp

final class AppsUserProvidedSourceURLTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_700_000_000)
    private let hint = "https://downloads.vendor.com/editor"

    private func item(_ name: String = "Editor", id: String = "test.editor", link: String? = nil) -> AppsInventoryItem {
        AppsInventoryItem(path: "synthetic://apps/\(name).app", bundleIdentifier: id, displayName: name,
                          version: "1", sourcePath: "synthetic://apps", userProvidedSourceURL: link)
    }

    func testURLValidationIsOfflineAndConservative() {
        for valid in [hint, "https://vendor.com", "https://vendor.com:443/download", "https://sub.vendor.co.uk/releases"] {
            XCTAssertEqual(AppsUserProvidedSourceURL.validated(valid), valid)
        }
        for invalid in ["http://vendor.com", "file:///Applications/App.app", "javascript:alert(1)",
                        "https://user:password@vendor.com", "https://vendor.com?token=secret", "https://vendor.com/#x",
                        "https://vendor.com:8443", "https://localhost", "https://app.local", "https://app.internal",
                        "https://127.0.0.1", "https://10.0.0.1", "https://[::1]", "https://2130706433",
                        "https://vendor.com\n", "https://vendor.com/\u{0000}", "https://vendor.com/%0a",
                        "https://vendor.com/../download", "https://vendor.com\\evil", "https://bad_host.com",
                        "https://-vendor.com", "https://vendor..com", "https://" + String(repeating: "a", count: 64) + ".com",
                        "https://vendor.com/" + String(repeating: "a", count: 2048)] {
            XCTAssertNil(AppsUserProvidedSourceURL.validated(invalid), invalid)
        }
        XCTAssertNil(AppsUserProvidedSourceURL.validated(nil))
    }

    func testLegacyJSONWithoutFieldAndOldDecoderCompatibility() throws {
        let data = Data(#"{"schemaVersion":1,"createdAt":"2023-11-14T22:13:20Z","applications":[{"name":"Editor","bundleIdentifier":"test.editor","version":"1"}]}"#.utf8)
        let legacy = try AppsBackupCodec.decode(data)
        XCTAssertNil(legacy.applications[0].userProvidedSourceURL)
        var entry = legacy.applications[0]; entry.userProvidedSourceURL = hint
        let updated = AppsBackupDocument(schemaVersion: 1, createdAt: date, applications: [entry])
        let encoded = try AppsBackupCodec.encode(updated)
        XCTAssertEqual(try AppsBackupCodec.decode(encoded).applications[0].userProvidedSourceURL, hint)
        struct OldEntry: Decodable { let name: String; let bundleIdentifier: String?; let version: String }
        struct OldDocument: Decodable { let schemaVersion: Int; let applications: [OldEntry] }
        XCTAssertEqual(try JSONDecoder().decode(OldDocument.self, from: encoded).applications[0].name, "Editor")
    }

    func testInventoryDocumentJSONAndManifestKeepPerRecordHint() throws {
        let items = [item(link: hint)]
        let document = try AppsBackupCodec.document(items: items, date: date)
        let json = try AppsBackupCodec.encode(document)
        XCTAssertEqual(try AppsBackupCodec.decode(json).applications[0].userProvidedSourceURL, hint)
        let manifest = try AppsBackupArchiveCodec.manifest(items: items, date: date)
        let data = try AppsBackupArchiveCodec.encodeManifest(manifest)
        let brew = try AppsBackupArchiveCodec.encodeBrewfile(manifest)
        let restored = try AppsBackupArchiveCodec.decode(manifestData: data, brewfileData: brew)
        XCTAssertEqual(restored.applications[0].userProvidedSourceURL, hint)
        XCTAssertEqual(try AppsBackupCodec.decode(AppsBackupCodec.encode(restored)).applications[0].userProvidedSourceURL, hint)
    }

    func testZipRoundTripAndLegacyArchiveWithoutField() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "user-source-zip")
        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        let modern = root.appendingPathComponent("modern.zip")
        try store.writeArchive(items: [item(link: hint)], to: modern, date: date)
        XCTAssertEqual(try store.readBackup(from: modern).applications[0].userProvidedSourceURL, hint)
        let legacy = root.appendingPathComponent("legacy.zip")
        try store.writeArchive(items: [item()], to: legacy, date: date)
        XCTAssertNil(try store.readBackup(from: legacy).applications[0].userProvidedSourceURL)
        let oldManifest = try AppsBackupArchiveCodec.encodeManifest(AppsBackupArchiveCodec.manifest(items: [item()], date: date))
        XCTAssertFalse(String(decoding: oldManifest, as: UTF8.self).contains("userProvidedSourceURL"))
    }

    func testInvalidLinkDoesNotLoseAnyJSONOrArchiveEntries() throws {
        let items = [item("Bad", id: "test.bad", link: "javascript:alert(1)"), item("Good", id: "test.good", link: hint)]
        let document = try AppsBackupCodec.document(items: items, date: date)
        XCTAssertEqual(document.applications.count, 2)
        XCTAssertNil(document.applications.first { $0.name == "Bad" }?.userProvidedSourceURL)
        let manifest = try AppsBackupArchiveCodec.manifest(items: items, date: date)
        var object = try JSONSerialization.jsonObject(with: AppsBackupArchiveCodec.encodeManifest(manifest)) as! [String: Any]
        var apps = object["applications"] as! [[String: Any]]
        apps[0]["userProvidedSourceURL"] = "https://127.0.0.1/private"
        object["applications"] = apps
        let imported = try AppsBackupArchiveCodec.decode(manifestData: JSONSerialization.data(withJSONObject: object),
                                                        brewfileData: AppsBackupArchiveCodec.encodeBrewfile(manifest))
        XCTAssertEqual(imported.applications.count, 2)
        XCTAssertNil(imported.applications[0].userProvidedSourceURL)
        XCTAssertEqual(imported.applications[1].userProvidedSourceURL, hint)
        var json = try JSONSerialization.jsonObject(with: AppsBackupCodec.encode(document)) as! [String: Any]
        var entries = json["applications"] as! [[String: Any]]
        entries[0]["userProvidedSourceURL"] = "http://vendor.com"
        json["applications"] = entries
        let restored = try AppsBackupCodec.decode(JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(restored.applications.count, 2)
        XCTAssertNil(restored.applications[0].userProvidedSourceURL)
        XCTAssertEqual(restored.applications[1].userProvidedSourceURL, hint)
    }

    func testDuplicateBundleIDsNeverSpreadHintsAndRemainReview() throws {
        let items = [item("First", link: hint), item("Second"), item("Third", link: "https://other-vendor.com/download")]
        let document = try AppsBackupCodec.document(items: items, date: date)
        let manifest = try AppsBackupArchiveCodec.manifest(items: items, date: date)
        let restored = try AppsBackupArchiveCodec.decode(manifestData: AppsBackupArchiveCodec.encodeManifest(manifest),
                                                        brewfileData: AppsBackupArchiveCodec.encodeBrewfile(manifest))
        for value in [document, restored] {
            XCTAssertEqual(value.applications.first { $0.name == "First" }?.userProvidedSourceURL, hint)
            XCTAssertNil(value.applications.first { $0.name == "Second" }?.userProvidedSourceURL)
            XCTAssertEqual(value.applications.first { $0.name == "Third" }?.userProvidedSourceURL, "https://other-vendor.com/download")
            XCTAssertTrue(AppsBackupMatcher.compare(value, with: []).allSatisfy { $0.status == .review })
        }
    }

    func testBrewfileAndHomebrewCommandsUnchangedAndPackagesDoNotGainHints() throws {
        let formula = AppsInventoryItem(path: "package://git", bundleIdentifier: "", displayName: "git", version: "1",
            sourcePath: "Synthetic", kind: .homebrewFormula, managerIdentifier: "git", installationManager: .homebrewFormula,
            userProvidedSourceURL: hint)
        let old = try AppsBackupArchiveCodec.manifest(items: [item(), formula], date: date)
        let new = try AppsBackupArchiveCodec.manifest(items: [item(link: hint), formula], date: date)
        XCTAssertEqual(try AppsBackupArchiveCodec.encodeBrewfile(old), try AppsBackupArchiveCodec.encodeBrewfile(new))
        func restore(_ manifest: AppsBackupManifest) throws -> [AppsBackupComparison] {
            AppsBackupMatcher.compare(try AppsBackupArchiveCodec.decode(manifestData: AppsBackupArchiveCodec.encodeManifest(manifest),
                brewfileData: AppsBackupArchiveCodec.encodeBrewfile(manifest)), with: [])
        }
        XCTAssertEqual(AppsRestorePlanner.rows(from: try restore(old)).compactMap(\.command),
                       AppsRestorePlanner.rows(from: try restore(new)).compactMap(\.command))
        XCTAssertNil(try AppsBackupCodec.document(items: [formula], date: date).applications[0].userProvidedSourceURL)
    }

    func testCaskEnrichmentPreservesOnlyTheOriginalAppHint() throws {
        let json = #"{"formulae":[],"casks":[{"token":"editor","name":["Editor"],"version":"1","installed":"1","bundle":"test.editor","artifacts":[{"app":["Editor.app"]}]}]}"#
        let parsed = try XCTUnwrap(AppsPackageManagerReader.parseHomebrew(Data(json.utf8)))
        let merged = AppsPackageManagerReader.mergeCaskApplications(applicationItems: [item(link: hint)],
            packageItems: parsed.items, caskBundleIdentifiers: parsed.caskBundleIdentifiers,
            caskApplicationNames: parsed.caskApplicationNames)
        let app = try XCTUnwrap(merged.first { $0.kind == .macOSApplication })
        XCTAssertEqual(app.installationManager, .homebrewCask)
        XCTAssertEqual(app.userProvidedSourceURL, hint)
        XCTAssertEqual(try AppsBackupCodec.document(items: merged, date: date).applications.first { $0.kind == .macOSApplication }?.userProvidedSourceURL, hint)
    }

    func testInvalidCoreStructureStillRejected() throws {
        let manifest = try AppsBackupArchiveCodec.manifest(items: [item(link: hint)], date: date)
        var object = try JSONSerialization.jsonObject(with: AppsBackupArchiveCodec.encodeManifest(manifest)) as! [String: Any]
        var apps = object["applications"] as! [[String: Any]]
        apps[0]["relativePath"] = "../escape.app"; object["applications"] = apps
        XCTAssertThrowsError(try AppsBackupArchiveCodec.decode(manifestData: JSONSerialization.data(withJSONObject: object),
            brewfileData: AppsBackupArchiveCodec.encodeBrewfile(manifest)))
    }
}
