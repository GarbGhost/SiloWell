import XCTest
@testable import SiloWellApp

final class AppsExistingAuditTests: XCTestCase {
    func testDuplicateCaskIdentifiersFailClosedBeforeDictionaryMerge() throws {
        let record: [String: Any] = ["token": "sample", "installed": "1.0", "name": ["Sample"], "bundle": "test.sample"]
        let json = try JSONSerialization.data(withJSONObject: ["formulae": [], "casks": [record, record]])
        XCTAssertNil(AppsPackageManagerReader.parseHomebrew(json), "Duplicate manager identities must not reach Dictionary(uniqueKeysWithValues:)")
    }

    func testDiscoveryArchiveImportCompareAndRestorePlanWithoutRealApplications() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-full-cycle")
        let apps = root.appendingPathComponent("Applications")
        let contents = apps.appendingPathComponent("Sample.app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "test.sample", "CFBundleName": "Sample", "CFBundleShortVersionString": "1.0"], format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let inventory = AppsInventoryScanner.scan(roots: [apps])
        XCTAssertTrue(inventory.issues.isEmpty)
        XCTAssertEqual(inventory.items.count, 1)
        let brew = #"{"formulae":[{"name":"git","installed":[{"version":"2.0"}]}],"casks":[{"token":"sample","installed":"1.0","bundle":"test.sample","artifacts":[{"app":["Sample.app"]}]}]}"#
        let packages = try XCTUnwrap(AppsPackageManagerReader.parseHomebrew(Data(brew.utf8)))
        let merged = AppsPackageManagerReader.mergeCaskApplications(applicationItems: inventory.items, packageItems: packages.items, caskBundleIdentifiers: packages.caskBundleIdentifiers, caskApplicationNames: packages.caskApplicationNames)
        let archive = root.appendingPathComponent("inventory.zip")
        try AppsBackupArchiveCodec.write(items: merged, to: archive)
        let imported = try AppsBackupArchiveCodec.read(from: archive)
        XCTAssertTrue(AppsBackupMatcher.compare(imported, with: merged).allSatisfy { $0.status == .installed })
        let missing = AppsBackupMatcher.compare(imported, with: [])
        let plan = AppsRestorePlanner.rows(from: missing)
        XCTAssertTrue(plan.contains { $0.command == "brew install git" })
        XCTAssertTrue(plan.contains { $0.command == "brew install --cask sample" })
        XCTAssertNotNil(AppsRestorePlanner.brewfilePreview(for: missing, taps: imported.taps ?? []))
        XCTAssertEqual(try Data(contentsOf: contents.appendingPathComponent("Info.plist")), plist)
    }

    func testExistingDownloadsLocalizationsAreAligned() {
        for key in ["title", "explanation", "selectAll", "selectNone", "refresh", "conflict", "success", "failure", "empty", "sorting", "loading", "report", "later", "sort", "open", "offer"] {
            for language in ["ru", "en"] {
                XCTAssertNotEqual(SiloWellLocalization.text("existing." + key, locale: Locale(identifier: language)), "existing." + key)
            }
        }
    }
}
