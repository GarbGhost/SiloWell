import Foundation

/// An API observation, deliberately separate from the manually reviewed catalog.
struct AppsAppStoreSearch {
    enum Outcome: Equatable {
        case found(URL), notFound, mismatch, unavailable
        var localizationKey: String {
            switch self {
            case .found: "apps.store.found"
            case .notFound: "apps.store.notFound"
            case .mismatch: "apps.store.mismatch"
            case .unavailable: "apps.store.unavailable"
            }
        }
    }
    static let maximumBytes = 512 * 1024
    let session: URLSession

    init(session: URLSession? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        self.session = session ?? URLSession(configuration: configuration)
    }

    static func eligible(_ comparison: AppsBackupComparison) -> Bool {
        let entry = comparison.entry
        return comparison.status == .missing
            && (entry.kind == nil || entry.kind == .macOSApplication)
            && (entry.installationManager == nil || entry.installationManager == .macOSApplication)
            && validID(entry.bundleIdentifier ?? "")
            && AppsRestoreSources.builtIn.resolve(comparison) == nil
            && AppsRestorePlanner.command(for: entry) == nil
    }

    private static func validID(_ id: String) -> Bool {
        id.utf8.count <= 255 && id.range(of: #"\A[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+\z"#, options: .regularExpression) != nil
    }

    /// No network activity until explicitly called by the search button.
    func search(bundleID: String, name: String) async -> Outcome {
        guard Self.validID(bundleID), !name.isEmpty, name.utf8.count <= 512 else { return .unavailable }
        var url = URLComponents(string: "https://itunes.apple.com/search")!
        url.queryItems = [URLQueryItem(name: "term", value: name),
                          URLQueryItem(name: "media", value: "software"),
                          URLQueryItem(name: "entity", value: "desktopSoftware"),
                          URLQueryItem(name: "country", value: "us"),
                          URLQueryItem(name: "limit", value: "50")]
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.url == request.url,
                  response.expectedContentLength <= Int64(Self.maximumBytes) else { return .unavailable }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < Self.maximumBytes else { return .unavailable }
                data.append(byte)
            }
            return Self.parse(data, bundleID: bundleID)
        } catch { return .unavailable }
    }

    static func parse(_ data: Data, bundleID: String) -> Outcome {
        struct Envelope: Decodable { let resultCount: Int; let results: [Item] }
        struct Item: Decodable {
            let bundleId: String?
            let kind: String?
            let trackId: Int64?
            let trackViewUrl: String?
        }
        guard data.count <= maximumBytes,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.resultCount == envelope.results.count, envelope.results.count <= 50 else { return .unavailable }
        if envelope.results.isEmpty { return .notFound }
        let matches = envelope.results.filter { $0.bundleId == bundleID && $0.kind == "mac-software" }
        guard matches.count == 1 else { return .mismatch }
        let item = matches[0]
        guard let id = item.trackId, id > 0, let raw = item.trackViewUrl,
              var c = URLComponents(string: raw), c.scheme == "https", c.host == "apps.apple.com",
              c.user == nil, c.password == nil, c.port == nil, c.fragment == nil,
              (c.queryItems ?? []).allSatisfy({ ($0.name == "mt" && $0.value == "12") || ($0.name == "uo" && $0.value == "4") }),
              !raw.contains("%"), !raw.contains("\\"),
              c.path.range(of: "\\A/(?:[a-z]{2}/)?app/(?:[A-Za-z0-9_-]+/)?id\(id)\\z", options: .regularExpression) != nil else { return .unavailable }
        // Discard Apple store attribution parameters; never invent a different path.
        c.query = nil
        guard let url = c.url else { return .unavailable }
        return .found(url)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
