import Foundation

/// Read-only, injectable Caskroom receipt scanner. Callers choose the root;
/// this type never resolves a user directory or invokes Homebrew.
enum AppsCaskReceiptScanner {
    struct Receipt: Equatable, Sendable {
        let token: String
        let version: String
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
                  let versions = try? fileManager.contentsOfDirectory(at: tokenDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for versionDirectory in versions {
                guard isContained(versionDirectory, in: canonicalRoot, fileManager: fileManager),
                  let metadata = try? fileManager.contentsOfDirectory(at: versionDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { continue }
                for metadataDirectory in metadata where metadataDirectory.lastPathComponent == ".metadata" {
                    guard isContained(metadataDirectory, in: canonicalRoot, fileManager: fileManager),
                          let generations = try? fileManager.contentsOfDirectory(at: metadataDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
                    for generation in generations {
                        guard isContained(generation, in: canonicalRoot, fileManager: fileManager),
                              let files = try? fileManager.contentsOfDirectory(at: generation, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
                        for file in files where file.lastPathComponent == "INSTALL_RECEIPT.json" {
                            guard isContained(file, in: canonicalRoot, fileManager: fileManager),
                                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                                  let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count <= 256 * 1024,
                                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                                  let token = object["token"] as? String, token == tokenDirectory.lastPathComponent,
                                  let version = object["version"] as? String, !version.isEmpty else { continue }
                            let receipt = Receipt(token: token, version: version)
                            if let existing = receipts[token], existing != receipt {
                                receipts.removeValue(forKey: token)
                                collisions.insert(token)
                            } else if !collisions.contains(token) {
                                receipts[token] = receipt
                            }
                        }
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
