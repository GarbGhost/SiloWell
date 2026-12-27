import Foundation

/// Read-only lookup against Homebrew's public Cask catalog (`formulae.brew.sh/api/cask.json`).
/// Matches installed `.app` bundles strictly by unique `.app` filename or display name
/// to recover the developer's official homepage URL and optional Cask token without any server.
actor AppsCaskCatalogLookup {
    static let shared = AppsCaskCatalogLookup()

    struct Entry: Codable, Equatable, Sendable {
        let token: String
        let homepage: String
        let appNames: [String]
        let names: [String]
    }

    struct Index: Sendable {
        let byToken: [String: Entry]
        let byAppFile: [String: Entry]
        let byName: [String: Entry]

        static func build(from entries: [Entry]) -> Index {
            var tokenMap: [String: Entry] = [:]
            var appMap: [String: Entry?] = [:]
            var nameMap: [String: Entry?] = [:]
            for entry in entries {
                tokenMap[entry.token.lowercased()] = entry
                for app in entry.appNames {
                    let key = app.lowercased()
                    if let existing = appMap[key] {
                        if existing?.token != entry.token { appMap[key] = .some(nil) }
                    } else {
                        appMap[key] = entry
                    }
                }
                for name in entry.names {
                    let key = name.lowercased()
                    if let existing = nameMap[key] {
                        if existing?.token != entry.token { nameMap[key] = .some(nil) }
                    } else {
                        nameMap[key] = entry
                    }
                }
            }
            return Index(
                byToken: tokenMap,
                byAppFile: appMap.compactMapValues { $0 },
                byName: nameMap.compactMapValues { $0 }
            )
        }

        func match(for item: AppsInventoryItem) -> Entry? {
            if let manager = item.managerIdentifier, manager.hasPrefix("homebrew:cask:") {
                let fullToken = String(manager.dropFirst("homebrew:cask:".count)).lowercased()
                let shortToken = fullToken.split(separator: "/").last.map(String.init) ?? fullToken
                if let byToken = byToken[fullToken] ?? byToken[shortToken] {
                    return byToken
                }
            }
            let fileName = URL(fileURLWithPath: item.path).lastPathComponent.lowercased()
            if fileName.hasSuffix(".app"), let exact = byAppFile[fileName] {
                return exact
            }
            let display = item.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !display.isEmpty, let byDisplay = byName[display] {
                return byDisplay
            }
            return nil
        }
    }

    private static let catalogURL = URL(string: "https://formulae.brew.sh/api/cask.json")!
    private static let cacheTTL: TimeInterval = 24 * 60 * 60

    private var cachedIndex: Index?
    private var loadedAt: Date?

    private var cacheFileURL: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support
            .appendingPathComponent("SiloWell", isDirectory: true)
            .appendingPathComponent("Cache", isDirectory: true)
            .appendingPathComponent("cask-catalog.json")
    }

    func enrich(_ items: [AppsInventoryItem]) async -> [AppsInventoryItem]? {
        guard let index = await loadIndex() else { return nil }
        var changed = false
        let updated = items.map { item -> AppsInventoryItem in
            guard item.kind == .macOSApplication,
                  item.detectedSourceKind != "appStore",
                  let match = index.match(for: item) else {
                return item
            }
            var copy = item
            var itemChanged = false
            if copy.installationManager != .homebrewCask, copy.detectedCaskToken != match.token {
                copy.detectedCaskToken = match.token
                itemChanged = true
            }
            if let validURL = AppsUserProvidedSourceURL.validated(match.homepage),
               copy.detectedSourceURL != validURL {
                let host = URLComponents(string: validURL)?.host?.lowercased() ?? ""
                copy.detectedSourceURL = validURL
                copy.detectedSourceKind = (host == "github.com" || host == "www.github.com") ? "github" : "website"
                itemChanged = true
            }
            if itemChanged { changed = true }
            return copy
        }
        return changed ? updated : nil
    }

    private func loadIndex() async -> Index? {
        if let cachedIndex, let loadedAt, Date().timeIntervalSince(loadedAt) < Self.cacheTTL {
            return cachedIndex
        }
        if let disk = readDiskCache(), Date().timeIntervalSince(disk.date) < Self.cacheTTL {
            let index = Index.build(from: disk.entries)
            cachedIndex = index
            loadedAt = Date()
            return index
        }
        guard let fetched = await fetchCatalog() else {
            if let disk = readDiskCache() {
                let index = Index.build(from: disk.entries)
                cachedIndex = index
                loadedAt = Date()
                return index
            }
            return nil
        }
        writeDiskCache(fetched)
        let index = Index.build(from: fetched)
        cachedIndex = index
        loadedAt = Date()
        return index
    }

    private func fetchCatalog() async -> [Entry]? {
        var request = URLRequest(url: Self.catalogURL)
        request.timeoutInterval = 12
        request.setValue("SiloWell", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              data.count <= 32 * 1024 * 1024 else {
            return nil
        }
        return Self.parseHomebrewCaskCatalog(data)
    }

    static func parseHomebrewCaskCatalog(_ data: Data) -> [Entry]? {
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return nil
        }
        var entries: [Entry] = []
        entries.reserveCapacity(raw.count)
        for obj in raw {
            guard let token = (obj["token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !token.isEmpty,
                  let homepageRaw = obj["homepage"] as? String,
                  let homepage = AppsUserProvidedSourceURL.validated(homepageRaw) else {
                continue
            }
            let names = (obj["name"] as? [String] ?? []).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }

            var appNames: [String] = []
            if let artifacts = obj["artifacts"] as? [[String: Any]] {
                for artifact in artifacts {
                    if let apps = artifact["app"] as? [Any] {
                        for element in apps {
                            if let name = element as? String, name.lowercased().hasSuffix(".app") {
                                appNames.append(URL(fileURLWithPath: name).lastPathComponent)
                            }
                        }
                    }
                }
            }
            if !appNames.isEmpty || !names.isEmpty {
                entries.append(Entry(token: token, homepage: homepage, appNames: appNames, names: names))
            }
        }
        return entries
    }

    private func readDiskCache() -> (entries: [Entry], date: Date)? {
        guard let url = cacheFileURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date,
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([Entry].self, from: data),
              !entries.isEmpty else {
            return nil
        }
        return (entries, modified)
    }

    private func writeDiskCache(_ entries: [Entry]) {
        guard let url = cacheFileURL else { return }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
