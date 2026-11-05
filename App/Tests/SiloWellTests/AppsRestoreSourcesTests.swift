import XCTest
@testable import SiloWellApp

private final class RestoreSourceNetworkTrap: URLProtocol {
    private static let lock = NSLock()
    private static var count = 0
    static var requests: Int { lock.lock(); defer { lock.unlock() }; return count }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.count += 1; Self.lock.unlock()
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }
    override func stopLoading() {}
}

final class AppsRestoreSourcesTests: XCTestCase {
    private func source(_ target: AppsRestoreSourceTarget = .website(host: "developer.example"),
                        url: String = "https://developer.example/app") -> AppsRestoreSource {
        AppsRestoreSource(target: target, url: URL(string: url)!, evidence: "Synthetic test evidence, not a real product",
                          evidenceURLs: [URL(string: "https://developer.example/evidence")!])
    }
    private func record(_ sources: [AppsRestoreSource]? = nil, id: String = "test.example.editor") -> AppsRestoreSourceRecord {
        AppsRestoreSourceRecord(bundleIdentifier: id, application: "Synthetic Editor", developer: "Synthetic Developer",
                                checkedOn: Date(timeIntervalSince1970: 1_700_000_000), sources: sources ?? [source()])
    }
    private func comparison(id: String? = "test.example.editor", name: String = "Synthetic Editor",
                            status: AppsBackupStatus = .missing, kind: AppsInventoryKind? = .macOSApplication,
                            manager: AppsInventoryKind? = nil) -> AppsBackupComparison {
        AppsBackupComparison(id: 0, entry: AppsBackupEntry(name: name, bundleIdentifier: id, version: "1",
            kind: kind, managerIdentifier: nil, installationManager: manager), status: status, installedVersions: [], installedCopies: [])
    }

    func testExactBundleIDResolvesWithoutDependingOnDisplayName() throws {
        let expected = record()
        let resolver = try AppsRestoreSources(catalog: [expected])
        XCTAssertEqual(resolver.resolve(comparison(name: "Changed display name")), expected)
    }

    func testMissingUnknownAndSimilarIdentifiersNeverMatch() throws {
        let resolver = try AppsRestoreSources(catalog: [record()])
        for id in [nil, "", "test.unknown.editor", "test.example.editor.helper", "test.example.edito", "TEST.example.editor", "test.example.editor "] {
            XCTAssertNil(resolver.resolve(comparison(id: id)), "No guessing: \(id ?? "nil")")
        }
    }

    func testSameNameForDifferentBundleIDDoesNotMatch() throws {
        let resolver = try AppsRestoreSources(catalog: [record()])
        XCTAssertNil(resolver.resolve(comparison(id: "test.another.editor", name: "Synthetic Editor")))
    }

    func testReviewInstalledAndHomebrewRowsDoNotOfferConfirmedRestore() throws {
        let resolver = try AppsRestoreSources(catalog: [record()])
        for status in [AppsBackupStatus.review, .installed, .differentVersion] {
            XCTAssertNil(resolver.resolve(comparison(status: status)))
        }
        XCTAssertNil(resolver.resolve(comparison(kind: .homebrewCask, manager: .homebrewCask)))
        XCTAssertNil(resolver.resolve(comparison(manager: .homebrewCask)))
        XCTAssertNil(resolver.resolve(comparison(kind: .npmGlobal)))
    }

    func testAllFourSourceTypesRemainAlternativeInformation() throws {
        let alternatives = [source(),
            source(.macAppStore(id: "123456"), url: "https://apps.apple.com/app/id123456"),
            source(.githubReleases(owner: "synthetic", repository: "editor"), url: "https://github.com/synthetic/editor/releases"),
            source(.homebrew(kind: .homebrewCask, token: "synthetic-editor"), url: "https://formulae.brew.sh/cask/synthetic-editor")]
        let expected = record(alternatives)
        let result = try AppsRestoreSources(catalog: [expected]).resolve(comparison())
        XCTAssertEqual(result?.sources, alternatives)
        XCTAssertEqual(result?.checkedOn, expected.checkedOn)
        XCTAssertEqual(result?.developer, expected.developer)
        let plan = AppsRestorePlanner.rows(from: [comparison()])
        XCTAssertTrue(AppsRestorePlanner.commands(for: plan, selectedIDs: [0]).isEmpty)
        XCTAssertNil(AppsRestorePlanner.brewfilePreview(forPlan: plan, taps: []))
    }

    func testUnsafeURLStructuresAreRejected() {
        for url in ["http://developer.example/app", "file:///tmp/app", "javascript:alert(1)",
                    "https://user:password@developer.example/app", "https://developer.example:443/app",
                    "https://developer.example/app?redirect=evil", "https://developer.example/app#fragment",
                    "https://developer.example/%2e%2e/app", "https://developer.example/../app",
                    "https://developer.example.evil/app"] {
            XCTAssertThrowsError(try AppsRestoreSources(catalog: [record([source(url: url)])]), url)
        }
    }

    func testSourceTypeIdentifiersAndHostsMustAgree() {
        let invalid = [
            source(.macAppStore(id: "123"), url: "https://apps.apple.com.evil/app/id123"),
            source(.macAppStore(id: "0123"), url: "https://apps.apple.com/app/id0123"),
            source(.macAppStore(id: "123"), url: "https://apps.apple.com/app/id456"),
            source(.githubReleases(owner: "official", repository: "editor"), url: "https://github.com/other/editor/releases"),
            source(.githubReleases(owner: "bad/name", repository: "editor"), url: "https://github.com/bad/name/editor/releases"),
            source(.githubReleases(owner: "official", repository: "editor"), url: "https://github.com/official/editor/releases/latest"),
            source(.homebrew(kind: .homebrewCask, token: "sample;bad"), url: "https://formulae.brew.sh/cask/sample;bad"),
            source(.homebrew(kind: .macOSApplication, token: "sample"), url: "https://formulae.brew.sh/cask/sample"),
            source(.homebrew(kind: .homebrewFormula, token: "sample"), url: "https://formulae.brew.sh/cask/sample")]
        for candidate in invalid { XCTAssertThrowsError(try AppsRestoreSources(catalog: [record([candidate])])) }
        XCTAssertNoThrow(try AppsRestoreSources(catalog: [record([
            source(.homebrew(kind: .homebrewFormula, token: "sample"), url: "https://formulae.brew.sh/formula/sample")])]))
    }

    func testContradictoryOrIncompleteCatalogFailsClosed() {
        XCTAssertThrowsError(try AppsRestoreSources(catalog: [record(), record()]))
        XCTAssertThrowsError(try AppsRestoreSources(catalog: [record(), record(id: "TEST.example.editor")]))
        XCTAssertThrowsError(try AppsRestoreSources(catalog: [record([])]))
        XCTAssertThrowsError(try AppsRestoreSources(catalog: [record(id: "not a bundle id")]))
        XCTAssertThrowsError(try AppsRestoreSources(catalog: [record([source(), source(url: "https://developer.example/other")])]))
        let noProof = AppsRestoreSource(target: .website(host: "developer.example"), url: URL(string: "https://developer.example/")!, evidence: "", evidenceURLs: [])
        XCTAssertThrowsError(try AppsRestoreSources(catalog: [record([noProof])]))
        let badDate = AppsRestoreSourceRecord(bundleIdentifier: "test.example.editor", application: "Test", developer: "Test",
            checkedOn: Date(timeIntervalSince1970: .infinity), sources: [source()])
        XCTAssertThrowsError(try AppsRestoreSources(catalog: [badDate]))
    }

    func testLegacyBackupNeedsNoNewFields() throws {
        let data = Data(#"{"schemaVersion":1,"createdAt":"2023-11-14T22:13:20Z","applications":[{"name":"Old Name","bundleIdentifier":"test.example.editor","version":"1"}]}"#.utf8)
        let document = try AppsBackupCodec.decode(data)
        let comparisons = AppsBackupMatcher.compare(document, with: [])
        XCTAssertNotNil(try AppsRestoreSources(catalog: [record()]).resolve(comparisons[0]))
        let encoded = try JSONSerialization.jsonObject(with: AppsBackupCodec.encode(document)) as! [String: Any]
        XCTAssertEqual(Set(encoded.keys), ["schemaVersion", "createdAt", "applications"])
    }

    func testSourceLookupLeavesHomebrewCommandsAndBrewfileUnchanged() throws {
        let entry = AppsBackupEntry(name: "Managed", bundleIdentifier: "test.example.editor", version: "1", kind: .macOSApplication,
            managerIdentifier: "homebrew:cask:sample", installationManager: .homebrewCask)
        let managed = AppsBackupComparison(id: 1, entry: entry, status: .missing, installedVersions: [], installedCopies: [])
        let plan = AppsRestorePlanner.rows(from: [managed])
        let before = AppsRestorePlanner.brewfilePreview(forPlan: plan, taps: [])
        XCTAssertNil(try AppsRestoreSources(catalog: [record()]).resolve(managed))
        XCTAssertEqual(AppsRestorePlanner.commands(for: plan, selectedIDs: [1]), ["brew install --cask sample"])
        XCTAssertEqual(before, "cask \"sample\"")
        XCTAssertEqual(before, AppsRestorePlanner.brewfilePreview(forPlan: plan, taps: []))
    }

    func testResolutionDoesNotRequestNetworkOrExecuteImportedMetadata() throws {
        XCTAssertTrue(URLProtocol.registerClass(RestoreSourceNetworkTrap.self))
        defer { URLProtocol.unregisterClass(RestoreSourceNetworkTrap.self) }
        let before = RestoreSourceNetworkTrap.requests
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "restore-source-no-execution")
        let marker = root.appendingPathComponent("must-not-exist")
        let resolver = try AppsRestoreSources(catalog: [record()])
        for _ in 0..<20 {
            XCTAssertNotNil(resolver.resolve(comparison(name: "$(touch '\(marker.path)')")))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(RestoreSourceNetworkTrap.requests, before)
    }

    func testBuiltInCatalogIsValidSmallAndHasReviewEvidence() throws {
        XCTAssertEqual(AppsRestoreSources.catalog.count, 2)
        XCTAssertNoThrow(try AppsRestoreSources(catalog: AppsRestoreSources.catalog))
        for item in AppsRestoreSources.catalog {
            XCTAssertEqual(AppsRestoreSources.builtIn.resolve(comparison(id: item.bundleIdentifier)), item)
            XCTAssertEqual(item.checkedOn, Date(timeIntervalSince1970: 1_793_836_800))
            XCTAssertTrue(item.sources.allSatisfy { !$0.evidence.isEmpty && !$0.evidenceURLs.isEmpty })
        }
    }

    func testSourceLocalizationsExistInBothLanguages() {
        for key in ["unknown", "website", "appStore", "github", "homebrew", "alternatives", "checkedOn", "catalogNotice"] {
            for lang in ["ru", "en"] {
                let full = "apps.restore.source.\(key)"
                XCTAssertNotEqual(SiloWellLocalization.text(full, locale: Locale(identifier: lang)), full)
            }
        }
    }
}
