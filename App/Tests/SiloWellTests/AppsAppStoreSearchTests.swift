import XCTest
@testable import SiloWellApp

private final class AppStoreHTTPStub: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    static var requests = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests += 1
        do {
            let (status, data) = try Self.handler!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class AppsAppStoreSearchTests: XCTestCase {
    private let id = "test.example.editor"
    private func payload(id: String = "test.example.editor", kind: String = "mac-software", url: String = "https://apps.apple.com/us/app/editor/id123") -> Data {
        try! JSONSerialization.data(withJSONObject: ["resultCount": 1, "results": [["bundleId": id, "kind": kind, "trackId": 123, "trackViewUrl": url]]])
    }
    private func client(status: Int = 200, data: Data? = nil, failure: URLError? = nil) -> AppsAppStoreSearch {
        AppStoreHTTPStub.requests = 0
        let body = data ?? payload()
        AppStoreHTTPStub.handler = { request in
            XCTAssertEqual(request.url?.host, "itunes.apple.com")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "entity" }?.value, "desktopSoftware")
            XCTAssertEqual(query.first { $0.name == "country" }?.value, "us")
            XCTAssertEqual(request.timeoutInterval, 10)
            if let failure { throw failure }
            return (status, body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AppStoreHTTPStub.self]
        return AppsAppStoreSearch(session: URLSession(configuration: config))
    }
    func testConstructionDoesNotSearchAndExplicitCallUsesEncodedQuery() async {
        let service = client()
        XCTAssertEqual(AppStoreHTTPStub.requests, 0)
        let result = await service.search(bundleID: id, name: "Synthetic & Editor")
        XCTAssertEqual(result, .found(URL(string: "https://apps.apple.com/us/app/editor/id123")!))
        XCTAssertEqual(AppStoreHTTPStub.requests, 1)
    }
    func testEmptyResultsAndExactIDMismatch() async {
        let none = await client(data: Data(#"{"resultCount":0,"results":[]}"#.utf8)).search(bundleID: id, name: "Editor")
        XCTAssertEqual(none, .notFound)
        for other in ["test.example.editor.helper", "TEST.example.editor", "test.other.editor"] {
            let result = await client(data: payload(id: other)).search(bundleID: id, name: "Editor")
            XCTAssertEqual(result, .mismatch)
        }
    }
    func testIOSResultNeverOffered() async {
        let result = await client(data: payload(kind: "software")).search(bundleID: id, name: "Editor")
        XCTAssertEqual(result, .mismatch)
    }
    func testAppleStoreParametersAreValidatedAndRemoved() {
        XCTAssertEqual(AppsAppStoreSearch.parse(payload(url: "https://apps.apple.com/us/app/editor/id123?mt=12&uo=4"), bundleID: id), .found(URL(string: "https://apps.apple.com/us/app/editor/id123")!))
        XCTAssertEqual(AppsAppStoreSearch.parse(payload(url: "https://apps.apple.com/app/id123?mt=8"), bundleID: id), .unavailable)
    }
    func testUnsafeURLsAndWrongTrackIDRejected() {
        for url in ["http://apps.apple.com/app/id123", "https://apps.apple.com.evil/app/id123", "https://user:pass@apps.apple.com/app/id123", "https://apps.apple.com/app/id456", "https://apps.apple.com/app/id123?x=1", "https://apps.apple.com/../app/id123", "https://apps.apple.com/app/id123#x", "https://apps.apple.com:443/app/id123"] {
            XCTAssertEqual(AppsAppStoreSearch.parse(payload(url: url), bundleID: id), .unavailable, url)
        }
    }
    func testHTTPFailureTimeoutMalformedAndOversizeAreUnavailable() async {
        let badStatus = await client(status: 503).search(bundleID: id, name: "Editor")
        XCTAssertEqual(badStatus, .unavailable)
        let timeout = await client(failure: URLError(.timedOut)).search(bundleID: id, name: "Editor")
        XCTAssertEqual(timeout, .unavailable)
        for body in [Data("invalid".utf8), Data(repeating: 32, count: AppsAppStoreSearch.maximumBytes + 1), Data(#"{"resultCount":1,"results":[]}"#.utf8)] {
            let result = await client(data: body).search(bundleID: id, name: "Editor")
            XCTAssertEqual(result, .unavailable)
        }
    }
    func testAmbiguousExactMatchesRejected() throws {
        let item = try JSONSerialization.jsonObject(with: payload()) as! [String: Any]
        let results = item["results"] as! [[String: Any]]
        let data = try JSONSerialization.data(withJSONObject: ["resultCount": 2, "results": results + results])
        XCTAssertEqual(AppsAppStoreSearch.parse(data, bundleID: id), .mismatch)
    }
    func testEligibilityLegacyZIPAndHomebrewPlanUnchanged() throws {
        let entry = try JSONDecoder().decode(AppsBackupEntry.self, from: Data(#"{"name":"Editor","bundleIdentifier":"test.example.editor","version":"1"}"#.utf8))
        func row(_ entry: AppsBackupEntry, status: AppsBackupStatus = .missing) -> AppsBackupComparison {
            AppsBackupComparison(id: 0, entry: entry, status: status, installedVersions: [], installedCopies: [])
        }
        XCTAssertTrue(AppsAppStoreSearch.eligible(row(entry)))
        XCTAssertFalse(AppsAppStoreSearch.eligible(row(entry, status: .review)))
        XCTAssertFalse(AppsAppStoreSearch.eligible(row(entry, status: .installed)))
        let brew = AppsBackupEntry(name: "Editor", bundleIdentifier: id, version: "1", kind: .macOSApplication, managerIdentifier: "editor", installationManager: .homebrewCask)
        let rows = [row(brew)]
        let before = AppsRestorePlanner.brewfilePreview(for: rows, taps: [])
        XCTAssertFalse(AppsAppStoreSearch.eligible(rows[0]))
        XCTAssertEqual(AppsRestorePlanner.command(for: brew), "brew install --cask editor")
        XCTAssertEqual(AppsRestorePlanner.brewfilePreview(for: rows, taps: []), before)
        let known = AppsBackupEntry(name: "OBS", bundleIdentifier: "com.obsproject.obs-studio", version: "1")
        XCTAssertFalse(AppsAppStoreSearch.eligible(row(known)))
        let noID = AppsBackupEntry(name: "Editor", bundleIdentifier: nil, version: "1")
        XCTAssertFalse(AppsAppStoreSearch.eligible(row(noID)))
    }
    func testInvalidIDNeverRequestsNetworkAndMessagesAreLocalized() async {
        let service = client()
        let result = await service.search(bundleID: "not an ID", name: "Editor")
        XCTAssertEqual(result, .unavailable)
        XCTAssertEqual(AppStoreHTTPStub.requests, 0)
        for lang in ["ru", "en"] {
            for key in ["search", "searching", "notice", "found", "notFound", "mismatch", "unavailable"] {
                let full = "apps.store." + key
                XCTAssertNotEqual(SiloWellLocalization.text(full, locale: Locale(identifier: lang)), full)
            }
        }
    }
}
