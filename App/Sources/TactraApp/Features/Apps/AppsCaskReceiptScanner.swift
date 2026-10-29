import Foundation

/// Read-only, injectable Caskroom receipt scanner. Callers choose the root;
/// this type never resolves a user directory or invokes Homebrew.
enum AppsCaskReceiptScanner {
    struct Receipt: Equatable, Sendable {
        let token: String
        let version: String
        let applicationNames: Set<String>
        let versionMatchesDirectory: Bool
    }

    static func scan(caskroomRoot: URL, fileManager: FileManager = .default) -> [String: Receipt] {
        let root = caskroomRoot.standardizedFileURL
        guard !isSymlink(root, fileManager: fileManager),
              let canonicalRoot = canonicalDirectory(root, fileManager: fileManager),
              let tokens = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [:] }
        var receipts: [String: Receipt] = [:]
        var collisions = Set<String>()
        for tokenDirectory in tokens where safeToken(tokenDirectory.lastPathComponent) {
            guard isContained(tokenDirectory, in: canonicalRoot, fileManager: fileManager),
                  (try? tokenDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let children = try? fileManager.contentsOfDirectory(at: tokenDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            let versionDirectories = children.filter {
                $0.lastPathComponent != ".metadata"
                    && safeVersion($0.lastPathComponent)
                    && isContained($0, in: canonicalRoot, fileManager: fileManager)
                    && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            var metadataDirectories: [(URL, String?)] = []
            let rootMetadata = tokenDirectory.appendingPathComponent(".metadata", isDirectory: true)
            metadataDirectories.append((rootMetadata, nil))
            for versionDirectory in versionDirectories {
                metadataDirectories.append((versionDirectory.appendingPathComponent(".metadata", isDirectory: true), versionDirectory.lastPathComponent))
            }

            for (metadataDirectory, pathVersion) in metadataDirectories {
                guard isContained(metadataDirectory, in: canonicalRoot, fileManager: fileManager),
                      (try? metadataDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      let metadataChildren = try? fileManager.contentsOfDirectory(at: metadataDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
                var receiptFiles = metadataChildren.filter { $0.lastPathComponent == "INSTALL_RECEIPT.json" }
                for generation in metadataChildren where generation.lastPathComponent != "INSTALL_RECEIPT.json" {
                    guard isContained(generation, in: canonicalRoot, fileManager: fileManager),
                          (try? generation.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                          let files = try? fileManager.contentsOfDirectory(at: generation, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
                    receiptFiles += files.filter { $0.lastPathComponent == "INSTALL_RECEIPT.json" }
                }
                for file in receiptFiles {
                    guard isContained(file, in: canonicalRoot, fileManager: fileManager),
                          !isSymlink(file, fileManager: fileManager),
                          (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                          let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count <= 256 * 1024,
                          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    let token = tokenDirectory.lastPathComponent
                    if let declaredToken = object["token"] as? String,
                       declaredToken != token && declaredToken.split(separator: "/").last.map(String.init) != token { continue }
                    let source = object["source"] as? [String: Any]
                    let declaredVersion = (source?["version"] as? String).flatMap(nonEmpty)
                        ?? (object["version"] as? String).flatMap(nonEmpty)
                    let inferredVersion = pathVersion ?? (versionDirectories.count == 1 ? versionDirectories.first?.lastPathComponent : nil)
                    let version = declaredVersion ?? inferredVersion
                    guard let version, safeVersion(version) else { continue }
                    let directoryVersions = pathVersion.map { [$0] } ?? versionDirectories.map(\.lastPathComponent)
                    let versionMatchesDirectory = (pathVersion != nil || directoryVersions.count <= 1)
                        && (directoryVersions.isEmpty || directoryVersions.contains(version))
                    let receipt = Receipt(token: token, version: version,
                                          applicationNames: applicationArtifactNames(object["uninstall_artifacts"]),
                                          versionMatchesDirectory: versionMatchesDirectory)
                    if let existing = receipts[token], existing != receipt {
                        receipts.removeValue(forKey: token)
                        collisions.insert(token)
                    } else if !collisions.contains(token) {
                        receipts[token] = receipt
                    }
                }
            }
        }
        return receipts.filter { !collisions.contains($0.key) }
    }

    private static func safeToken(_ value: String) -> Bool {
        value.range(of: #"^[a-z0-9][a-z0-9@._+/-]*$"#, options: .regularExpression) != nil
            && !value.contains("..") && value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
    }

    private static func safeVersion(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/")
            && !value.contains("\\") && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func applicationArtifactNames(_ value: Any?) -> Set<String> {
        guard let artifacts = value as? [[String: Any]] else { return [] }
        var names = Set<String>()
        for artifact in artifacts where artifact["app"] != nil {
            collectApplicationNames(artifact["app"]!, into: &names)
        }
        return names
    }

    private static func collectApplicationNames(_ value: Any, into names: inout Set<String>) {
        if let string = value as? String {
            let name = URL(fileURLWithPath: string).lastPathComponent
            if name.lowercased().hasSuffix(".app"), name.count > 4 { names.insert(name.lowercased()) }
        } else if let values = value as? [Any] {
            values.forEach { collectApplicationNames($0, into: &names) }
        }
    }

    private static func canonicalDirectory(_ url: URL, fileManager: FileManager) -> URL? {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              !isSymlink(url, fileManager: fileManager) else { return nil }
        return url.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func isContained(_ candidate: URL, in root: URL, fileManager: FileManager) -> Bool {
        var current = candidate.standardizedFileURL
        while current.path != root.path {
            guard current.path.hasPrefix(root.path + "/"), !isSymlink(current, fileManager: fileManager) else { return false }
            current.deleteLastPathComponent()
        }
        return true
    }

    private static func isSymlink(_ url: URL, fileManager: FileManager) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }
}

enum AppsCaskReceiptVerification: String, Equatable, Sendable {
    case verified, unverified, stale
}
