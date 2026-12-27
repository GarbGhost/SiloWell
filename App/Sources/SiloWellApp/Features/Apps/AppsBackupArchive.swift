import Foundation
import Darwin

/// Portable, data-only backup. Paths are relative labels and are never used to
/// open, install, or execute anything.
struct AppsBackupManifest: Codable, Equatable, Sendable {
    struct Application: Codable, Equatable, Sendable {
        let name: String
        let version: String
        let bundleIdentifier: String?
        let relativePath: String?
        let caskIdentifier: String?
        let caskLinkEvidence: String?
        var userProvidedSourceURL: String? = nil
        var detectedSourceKind: String? = nil
        var detectedSourceURL: String? = nil
    }
    struct Package: Codable, Equatable, Sendable {
        let identifier: String
        let name: String
        let version: String
        var isDependency: Bool? = nil
    }
    let schemaVersion: Int
    let createdAt: Date
    let applications: [Application]
    let formulae: [Package]
    let casks: [Package]
    let taps: [String]
}

enum AppsBackupArchiveCodec {
    typealias StagedArchivePublisher = (URL, URL, Bool) throws -> Void
    static let archiveLimit = 16 * 1024 * 1024
    static let manifestLimit = AppsBackupCodec.maxBytes
    static let brewfileLimit = 1024 * 1024
    private static let zip = URL(fileURLWithPath: "/usr/bin/zip")
    private static let unzip = URL(fileURLWithPath: "/usr/bin/unzip")

    static func manifest(items: [AppsInventoryItem], date: Date = Date()) throws -> AppsBackupManifest {
        let supported = items.filter { $0.kind != .npmGlobal }
        let apps = try supported.filter { $0.kind == .macOSApplication }
            .filter { !AppsSystemApplicationPolicy.shouldExclude(path: $0.path, bundleIdentifier: $0.bundleIdentifier) }
            .map { item -> AppsBackupManifest.Application in
                let relativePath = relativeLocation(item.path, root: item.sourcePath)
                let cask = item.installationManager == .homebrewCask ? item.managerIdentifier : nil
                let evidence: String?
                if cask != nil {
                    switch item.caskReceiptVerification {
                    case .verified: evidence = "bundle-id+artifact+verified-receipt"
                    case .stale: evidence = "bundle-id+artifact+stale-receipt"
                    case .unverified, .none: evidence = "bundle-id+artifact"
                    }
                } else { evidence = nil }
                return AppsBackupManifest.Application(
                    name: try clean(item.displayName), version: try clean(item.version),
                    bundleIdentifier: item.bundleIdentifier.isEmpty ? nil : try clean(item.bundleIdentifier),
                    relativePath: relativePath, caskIdentifier: cask, caskLinkEvidence: evidence,
                    userProvidedSourceURL: AppsUserProvidedSourceURL.validated(item.userProvidedSourceURL),
                    detectedSourceKind: item.detectedSourceKind,
                    detectedSourceURL: AppsUserProvidedSourceURL.validated(item.detectedSourceURL)
                )
            }
        let formulae = try packages(supported.filter { $0.kind == .homebrewFormula }, cask: false)
        let linkedCasks = supported.filter { $0.kind == .macOSApplication && $0.installationManager == .homebrewCask }
            .compactMap { app -> AppsInventoryItem? in
                guard let identifier = app.managerIdentifier else { return nil }
                return AppsInventoryItem(path: app.path, bundleIdentifier: "", displayName: app.installationManagerName ?? app.displayName,
                                         version: app.installationManagerVersion ?? "—", sourcePath: app.sourcePath,
                                         kind: .homebrewCask, managerIdentifier: identifier)
            }
        let caskItems = supported.filter { $0.kind == .homebrewCask } + linkedCasks
        let uniqueCaskItems = Dictionary(caskItems.compactMap { item -> (String, AppsInventoryItem)? in
            guard let identifier = item.managerIdentifier else { return nil }
            return (identifier, item)
        }, uniquingKeysWith: { first, _ in first }).values
        let casks = try packages(Array(uniqueCaskItems), cask: true)
        let taps = Set((formulae.map(\.identifier) + casks.map(\.identifier)).compactMap(tapFor)).sorted()
        let result = AppsBackupManifest(schemaVersion: 1, createdAt: date, applications: apps,
                                        formulae: formulae, casks: casks, taps: taps)
        try validate(result)
        return result
    }

    static func encodeManifest(_ manifest: AppsBackupManifest) throws -> Data {
        try validate(manifest)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(sanitized(manifest))
        guard data.count <= manifestLimit else { throw AppsBackupError.tooLarge }
        return data
    }

    static func encodeBrewfile(_ manifest: AppsBackupManifest) throws -> Data {
        try validate(manifest)
        var lines = manifest.taps.map { "tap \"\($0)\"" }
        lines += manifest.formulae.map { "brew \"\($0.identifier)\"" }
        lines += manifest.casks.map { "cask \"\($0.identifier)\"" }
        let data = Data((lines.sorted().joined(separator: "\n") + "\n").utf8)
        guard data.count <= brewfileLimit else { throw AppsBackupError.tooLarge }
        return data
    }

    static func decode(manifestData: Data, brewfileData: Data) throws -> AppsBackupDocument {
        guard manifestData.count <= manifestLimit, brewfileData.count <= brewfileLimit,
              let brewText = String(data: brewfileData, encoding: .utf8),
              let manifest = try? decodeManifest(manifestData) else { throw AppsBackupError.invalid }
        try validateBrewfile(brewText, matches: manifest)
        var entries: [AppsBackupEntry] = manifest.applications.map { app in
            AppsBackupEntry(name: app.name, bundleIdentifier: app.bundleIdentifier, version: app.version,
                            kind: .macOSApplication, managerIdentifier: app.caskIdentifier,
                            installationManager: app.caskIdentifier == nil ? nil : .homebrewCask,
                            relativePath: app.relativePath, caskLinkEvidence: app.caskLinkEvidence,
                            detectedSourceKind: app.detectedSourceKind,
                            detectedSourceURL: AppsUserProvidedSourceURL.validated(app.detectedSourceURL),
                            userProvidedSourceURL: app.userProvidedSourceURL)
        }
        entries += manifest.formulae.map {
            AppsBackupEntry(name: $0.name, bundleIdentifier: nil, version: $0.version,
                            kind: .homebrewFormula, managerIdentifier: $0.identifier,
                            installationManager: .homebrewFormula, isDependency: $0.isDependency)
        }
        entries += manifest.casks.map {
            AppsBackupEntry(name: $0.name, bundleIdentifier: nil, version: $0.version,
                            kind: .homebrewCask, managerIdentifier: "homebrew:cask:\($0.identifier)", installationManager: .homebrewCask)
        }
        guard entries.count <= AppsBackupCodec.maxEntries else { throw AppsBackupError.tooLarge }
        return AppsBackupDocument(schemaVersion: 2, createdAt: manifest.createdAt, applications: entries,
                                  taps: manifest.taps)
    }

    static func write(items: [AppsInventoryItem], date: Date = Date(), to destination: URL,
                      replacingExisting: Bool = false,
                      stagedArchivePublisher: StagedArchivePublisher? = nil) throws {
        let destinationExists = FileManager.default.fileExists(atPath: destination.path)
        if destinationExists {
            guard replacingExisting else { throw AppsBackupError.alreadyExists }
            let values = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw AppsBackupError.invalidDestination
            }
        }
        guard FileManager.default.fileExists(atPath: zip.path),
              FileManager.default.fileExists(atPath: unzip.path) else { throw AppsBackupError.io }
        let manifest = try manifest(items: items, date: date)
        let manifestData = try encodeManifest(manifest)
        let brewfileData = try encodeBrewfile(manifest)
        let parent = destination.deletingLastPathComponent()
        guard (try? parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw AppsBackupError.io }
        let staging = parent.appendingPathComponent(".silowell-backup-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            try brewfileData.write(to: staging.appendingPathComponent("Brewfile"), options: .atomic)
            try manifestData.write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
            let archiveURL = staging.appendingPathComponent("SiloWell-Backup.zip")
            let process = Process()
            process.executableURL = zip
            process.arguments = ["-X", "-q", archiveURL.path, "Brewfile", "manifest.json"]
            process.currentDirectoryURL = staging
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw AppsBackupArchiveProcessError(executable: "zip", status: process.terminationStatus)
            }
            guard (try Data(contentsOf: archiveURL)).count <= archiveLimit else { throw AppsBackupError.tooLarge }
            // Validate the exact staged artifact before publishing it.
            _ = try read(from: archiveURL)
            if let stagedArchivePublisher {
                try stagedArchivePublisher(archiveURL, destination, replacingExisting)
            } else if destinationExists {
                try atomicReplace(archiveURL, destination: destination)
            } else {
                guard !FileManager.default.fileExists(atPath: destination.path) else {
                    throw AppsBackupError.alreadyExists
                }
                try FileManager.default.moveItem(at: archiveURL, to: destination)
            }
        } catch let error as AppsBackupError {
            try? FileManager.default.removeItem(at: staging)
            throw error
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        try? FileManager.default.removeItem(at: staging)
    }

    private static func atomicReplace(_ stagedArchive: URL, destination: URL) throws {
        let result = stagedArchive.path.withCString { sourcePath in
            destination.path.withCString { destinationPath in
                Darwin.rename(sourcePath, destinationPath)
            }
        }
        guard result == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            throw POSIXError(code)
        }
    }

    static func read(from archiveURL: URL) throws -> AppsBackupDocument {
        guard (try? archiveURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile) == true,
              (try? archiveURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw AppsBackupError.invalidArchive
        }
        guard let fileSize = try? archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              fileSize > 0, fileSize <= archiveLimit else { throw AppsBackupError.tooLarge }
        let data: Data
        do { data = try Data(contentsOf: archiveURL, options: .mappedIfSafe) }
        catch { throw AppsBackupError.io }
        guard !data.isEmpty, data.count <= archiveLimit, data.count == fileSize else { throw AppsBackupError.tooLarge }
        let members = try validateZIP(data)
        let brewfile = try unzipMember(archiveURL, name: "Brewfile", limit: brewfileLimit)
        let manifest = try unzipMember(archiveURL, name: "manifest.json", limit: manifestLimit)
        guard members["Brewfile"]?.uncompressedSize == brewfile.count,
              members["manifest.json"]?.uncompressedSize == manifest.count else { throw AppsBackupError.invalidArchive }
        let decoded = try decode(manifestData: manifest, brewfileData: brewfile)
        return decoded
    }

    private struct Member { let uncompressedSize: Int; let localOffset: Int; let payloadEnd: Int }

    private static func validateZIP(_ data: Data) throws -> [String: Member] {
        guard data.count >= 22 else { throw AppsBackupError.invalidArchive }
        let lowerBound = max(0, data.count - 65_557)
        var eocd: Int?
        if data.count >= 22 {
            for offset in stride(from: data.count - 22, through: lowerBound, by: -1) {
                if u32(data, offset) == 0x06054b50 { eocd = offset; break }
            }
        }
        guard let end = eocd,
              u16(data, end + 4) == 0, u16(data, end + 6) == 0,
              u16(data, end + 8) == 2, u16(data, end + 10) == 2,
              u32(data, end + 16) != 0xffff_ffff, Int(u16(data, end + 20)) == data.count - end - 22 else {
            throw AppsBackupError.invalidArchive
        }
        let directoryOffset = Int(u32(data, end + 16))
        let directorySize = Int(u32(data, end + 12))
        guard directoryOffset >= 0, directorySize >= 0, directoryOffset + directorySize == end else { throw AppsBackupError.invalidArchive }
        var cursor = directoryOffset
        var result: [String: Member] = [:]
        for _ in 0..<2 {
            guard cursor + 46 <= end, u32(data, cursor) == 0x02014b50 else { throw AppsBackupError.invalidArchive }
            let flags = u16(data, cursor + 8), method = u16(data, cursor + 10)
            let compressed = Int(u32(data, cursor + 20)), uncompressed = Int(u32(data, cursor + 24))
            let nameLength = Int(u16(data, cursor + 28)), extraLength = Int(u16(data, cursor + 30)), commentLength = Int(u16(data, cursor + 32))
            let disk = u16(data, cursor + 34), external = u32(data, cursor + 38), local = Int(u32(data, cursor + 42))
            let next = cursor + 46 + nameLength + extraLength + commentLength
            guard next <= end, flags & 0x0001 == 0, disk == 0, method == 0 || method == 8,
                  uncompressed <= (nameLength == 7 ? brewfileLimit : manifestLimit),
                  compressed <= archiveLimit, local >= 0, local + 30 <= directoryOffset else { throw AppsBackupError.invalidArchive }
            let nameBytes = data[cursor + 46..<cursor + 46 + nameLength]
            guard let name = String(data: nameBytes, encoding: .utf8), ["Brewfile", "manifest.json"].contains(name),
                  result[name] == nil else { throw AppsBackupError.invalidArchive }
            let unixMode = UInt16((external >> 16) & 0xffff)
            let fileType = unixMode & 0xf000
            guard (fileType == 0 || fileType == 0x8000), external & 0x10 == 0,
                  u32(data, local) == 0x04034b50,
                  u16(data, local + 6) & 0x0001 == 0,
                  u16(data, local + 8) == method else { throw AppsBackupError.invalidArchive }
            let localNameLength = Int(u16(data, local + 26)), localExtraLength = Int(u16(data, local + 28))
            let localNameStart = local + 30
            let payloadStart = localNameStart + localNameLength + localExtraLength
            let payloadEnd = payloadStart + compressed
            guard payloadEnd <= directoryOffset,
                  data[localNameStart..<localNameStart + localNameLength].elementsEqual(nameBytes) else { throw AppsBackupError.invalidArchive }
            result[name] = Member(uncompressedSize: uncompressed, localOffset: local, payloadEnd: payloadEnd)
            cursor = next
        }
        let orderedMembers = result.values.sorted { $0.localOffset < $1.localOffset }
        guard cursor == end, Set(result.keys) == ["Brewfile", "manifest.json"],
              orderedMembers.count == 2, orderedMembers[0].payloadEnd <= orderedMembers[1].localOffset else {
            throw AppsBackupError.invalidArchive
        }
        return result
    }

    private static func unzipMember(_ archiveURL: URL, name: String, limit: Int) throws -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = unzip
        process.arguments = ["-p", archiveURL.path, name]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw AppsBackupError.invalidArchive }
        var data = Data()
        while data.count <= limit {
            let chunk = try output.fileHandleForReading.read(upToCount: min(64 * 1024, limit + 1 - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        if data.count > limit { process.terminate(); process.waitUntilExit(); throw AppsBackupError.tooLarge }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AppsBackupError.invalidArchive }
        return data
    }

    private static func decodeManifest(_ data: Data) throws -> AppsBackupManifest {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let value = try? decoder.decode(AppsBackupManifest.self, from: data) else { throw AppsBackupError.invalid }
        try validate(value)
        return sanitized(value)
    }

    private static func sanitized(_ manifest: AppsBackupManifest) -> AppsBackupManifest {
        var apps = manifest.applications
        for index in apps.indices {
            apps[index].userProvidedSourceURL = AppsUserProvidedSourceURL.validated(apps[index].userProvidedSourceURL)
            apps[index].detectedSourceURL = AppsUserProvidedSourceURL.validated(apps[index].detectedSourceURL)
        }
        return AppsBackupManifest(schemaVersion: manifest.schemaVersion, createdAt: manifest.createdAt,
                                  applications: apps, formulae: manifest.formulae, casks: manifest.casks, taps: manifest.taps)
    }

    private static func validate(_ manifest: AppsBackupManifest) throws {
        guard manifest.schemaVersion == 1 else { throw AppsBackupError.unsupported }
        guard manifest.applications.count + manifest.formulae.count + manifest.casks.count <= AppsBackupCodec.maxEntries else { throw AppsBackupError.tooLarge }
        for app in manifest.applications {
            _ = try clean(app.name); _ = try clean(app.version)
            if let id = app.bundleIdentifier { _ = try clean(id) }
            if let path = app.relativePath, !safeRelativePath(path) { throw AppsBackupError.invalid }
            guard (app.caskIdentifier == nil) == (app.caskLinkEvidence == nil) else { throw AppsBackupError.invalid }
        }
        for package in manifest.formulae + manifest.casks {
            _ = try clean(package.name); _ = try clean(package.version)
            guard safeBrewToken(package.identifier) else { throw AppsBackupError.invalid }
        }
        let caskIdentifiers = Set(manifest.casks.map { "homebrew:cask:\($0.identifier)" })
        let allowedEvidence: Set<String> = ["bundle-id+artifact", "bundle-id+artifact+verified-receipt", "bundle-id+artifact+stale-receipt"]
        guard manifest.applications.allSatisfy({ app in
            guard let cask = app.caskIdentifier else { return app.caskLinkEvidence == nil }
            return caskIdentifiers.contains(cask) && app.caskLinkEvidence.map(allowedEvidence.contains) == true
        }) else { throw AppsBackupError.invalid }
        guard Set(manifest.formulae.map(\.identifier)).count == manifest.formulae.count,
              Set(manifest.casks.map(\.identifier)).count == manifest.casks.count,
              manifest.taps == manifest.taps.sorted(), Set(manifest.taps).count == manifest.taps.count,
              manifest.taps.allSatisfy(safeTap),
              Set(manifest.taps) == Set((manifest.formulae.map(\.identifier) + manifest.casks.map(\.identifier)).compactMap(tapFor)) else {
            throw AppsBackupError.invalid
        }
    }

    private static func validateBrewfile(_ text: String, matches manifest: AppsBackupManifest) throws {
        var taps: [String] = [], formulae: [String] = [], casks: [String] = []
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            guard !line.isEmpty, !line.contains("\\"), !line.contains("#"),
                  let match = line.range(of: #"^(tap|brew|cask) \"([a-z0-9@._+/-]+)\"$"#, options: .regularExpression) else {
                throw AppsBackupError.invalidBrewfile
            }
            let directive = line[..<line.firstIndex(of: " ")!]
            let valueStart = line.index(line.firstIndex(of: "\"")!, offsetBy: 1)
            let valueEnd = line.index(before: line.endIndex)
            let value = String(line[valueStart..<valueEnd])
            guard match.lowerBound == line.startIndex else { throw AppsBackupError.invalidBrewfile }
            switch directive {
            case "tap": guard safeTap(value) else { throw AppsBackupError.invalidBrewfile }; taps.append(value)
            case "brew": guard safeBrewToken(value) else { throw AppsBackupError.invalidBrewfile }; formulae.append(value)
            case "cask": guard safeBrewToken(value) else { throw AppsBackupError.invalidBrewfile }; casks.append(value)
            default: throw AppsBackupError.invalidBrewfile
            }
        }
        guard taps.sorted() == manifest.taps, formulae.sorted() == manifest.formulae.map(\.identifier).sorted(),
              casks.sorted() == manifest.casks.map(\.identifier).sorted() else { throw AppsBackupError.invalidBrewfile }
    }

    private static func packages(_ items: [AppsInventoryItem], cask: Bool) throws -> [AppsBackupManifest.Package] {
        try items.map { item in
            guard let raw = item.managerIdentifier else { throw AppsBackupError.invalid }
            let id = cask && raw.hasPrefix("homebrew:cask:") ? String(raw.dropFirst("homebrew:cask:".count)) : raw
            guard safeBrewToken(id) else { throw AppsBackupError.invalid }
            return AppsBackupManifest.Package(identifier: id, name: try clean(item.displayName), version: try clean(item.version),
                                              isDependency: cask ? nil : item.isDependency)
        }.sorted { $0.identifier < $1.identifier }
    }

    private static func relativeLocation(_ path: String, root: String) -> String? {
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        let base = URL(fileURLWithPath: root).standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard full.hasPrefix(prefix) else { return nil }
        let value = String(full.dropFirst(prefix.count))
        return safeRelativePath(value) ? value : nil
    }

    private static func safeRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") &&
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
    private static func safeTap(_ value: String) -> Bool {
        value.range(of: #"^[a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*$"#, options: .regularExpression) != nil
    }
    private static func safeBrewToken(_ value: String) -> Bool {
        value.range(of: #"^[a-z0-9][a-z0-9@._+/-]*$"#, options: .regularExpression) != nil &&
            !value.contains("..") && !value.hasSuffix("/") && value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
    }
    private static func tapFor(_ value: String) -> String? {
        let pieces = value.split(separator: "/")
        guard pieces.count >= 2 else { return nil }
        let tap = "\(pieces[0])/\(pieces[1])"
        return ["homebrew/core", "homebrew/cask"].contains(tap) ? nil : tap
    }
    private static func clean(_ value: String) throws -> String {
        let normalized = value.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized.utf8.count <= AppsBackupCodec.maxStringBytes,
              !normalized.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw AppsBackupError.invalid }
        return normalized
    }
    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }
    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    }
}

private struct AppsBackupArchiveProcessError: LocalizedError {
    let executable: String
    let status: Int32
    var errorDescription: String? { "\(executable) exited with status \(status)." }
}
