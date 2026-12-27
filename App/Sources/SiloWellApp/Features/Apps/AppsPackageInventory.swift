import Foundation

enum AppsInventoryKind: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case macOSApplication
    case homebrewFormula
    case homebrewCask
    /// Retained only so legacy JSON v1/v2 records can be decoded and skipped.
    case npmGlobal

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .macOSApplication: "apps.section.macos"
        case .homebrewFormula: "apps.section.formula"
        case .homebrewCask: "apps.section.cask"
        case .npmGlobal: "apps.section.npm"
        }
    }

    var symbol: String {
        switch self {
        case .macOSApplication: "app.dashed"
        case .homebrewFormula: "shippingbox"
        case .homebrewCask: "cup.and.saucer"
        case .npmGlobal: "shippingbox.fill"
        }
    }

    var managerTitleKey: String {
        switch self {
        case .macOSApplication: "apps.manager.macos"
        case .homebrewFormula: "apps.manager.homebrewFormula"
        case .homebrewCask: "apps.manager.homebrewCask"
        case .npmGlobal: "apps.manager.npm"
        }
    }

    var managerDisplayName: String {
        switch self {
        case .macOSApplication: "macOS"
        case .homebrewFormula: "Homebrew Formula"
        case .homebrewCask: "Homebrew Cask"
        case .npmGlobal: "npm Global"
        }
    }
}

struct AppsCommandOutput: Sendable {
    enum Failure: Equatable, Sendable { case missing, launch, timeout, outputLimit, invalid }
    let data: Data
    let status: Int32?
    let failure: Failure?

    static func success(_ string: String) -> Self { Self(data: Data(string.utf8), status: 0, failure: nil) }
}

struct AppsCaskInventoryCounts: Equatable {
    let listedSeparately: Int
    let installed: Int
    let linkedToApplications: Int

    static func count(_ items: [AppsInventoryItem]) -> Self {
        let standalone = items.filter { $0.kind == .homebrewCask }
        let linkedIDs = Set(items.compactMap { item -> String? in
            guard item.kind == .macOSApplication,
                  item.installationManager == .homebrewCask,
                  let identifier = item.managerIdentifier else { return nil }
            return identifier
        })
        let standaloneIDs = Set(standalone.compactMap(\.managerIdentifier))
        let standaloneOnlyIDs = standaloneIDs.subtracting(linkedIDs)
        return Self(listedSeparately: standaloneOnlyIDs.count,
                    installed: standaloneIDs.union(linkedIDs).count,
                    linkedToApplications: linkedIDs.count)
    }
}

/// Executes only the fixed, read-only inventory commands. It never invokes a shell.
struct AppsPackageManagerReader: Sendable {
    typealias CommandRunner = @Sendable (URL, [String], TimeInterval, Int, [String: String]) -> AppsCommandOutput

    let isTestMode: Bool
    let brewExecutable: URL?
    let commandRunner: CommandRunner

    init(
        isTestMode: Bool,
        brewExecutable: URL? = nil,
        resolveExecutables: Bool = true,
        commandRunner: @escaping CommandRunner = { executable, arguments, timeout, maxOutputBytes, environment in
            AppsPackageManagerReader.run(executable: executable, arguments: arguments, timeout: timeout,
                                         maxOutputBytes: maxOutputBytes, environment: environment)
        }
    ) {
        self.isTestMode = isTestMode
        self.brewExecutable = isTestMode ? nil : (brewExecutable ?? (resolveExecutables ? Self.findExecutable("brew") : nil))
        self.commandRunner = commandRunner
    }

    func scan(applicationItems: [AppsInventoryItem] = [], includeHomebrew: Bool = true) -> AppsInventoryResult {
        if isTestMode {
            // Test mode receives the Apps fixtures from the filesystem scanner.
            // Do not replace them with demo package rows: synthetic package
            // presentation has its own explicit review mode.
            return AppsInventoryResult(items: applicationItems, issues: [])
        }

        var packages: [AppsInventoryItem] = []
        var issues: [AppsInventoryIssue] = []
        var caskBundleIdentifiers: [String: String] = [:]
        var caskApplicationNames: [String: String] = [:]
        var caskReceiptApplicationNames: [String: Set<String>] = [:]

        if includeHomebrew, let brewExecutable {
            let output = commandRunner(
                brewExecutable, ["info", "--json=v2", "--installed"], 12, 8 * 1024 * 1024,
                ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1",
                 "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_ENV_HINTS": "1"]
            )
            if let failure = output.failure {
                issues += Self.homebrewIssues(for: failure)
            } else if output.status != 0 {
                issues += Self.homebrewIssues(for: .launch)
            } else if let parsed = Self.parseHomebrew(output.data) {
                let receipts: [String: AppsCaskReceiptScanner.Receipt]
                if let prefix = Self.brewPrefix(for: brewExecutable) {
                    receipts = AppsCaskReceiptScanner.scan(caskroomRoot: prefix.appendingPathComponent("Caskroom", isDirectory: true))
                } else {
                    receipts = [:]
                }
                packages += Self.applyingReceiptVerification(receipts, to: parsed.items)
                for item in parsed.items where item.kind == .homebrewCask {
                    guard let identifier = item.managerIdentifier else { continue }
                    let fullToken = String(identifier.dropFirst("homebrew:cask:".count))
                    let token = fullToken.split(separator: "/").last.map(String.init) ?? fullToken
                    if let receipt = receipts[token] { caskReceiptApplicationNames[identifier] = receipt.applicationNames }
                }
                caskBundleIdentifiers = parsed.caskBundleIdentifiers
                caskApplicationNames = parsed.caskApplicationNames
            } else {
                issues += Self.homebrewIssues(for: .invalid)
            }
        } else if includeHomebrew {
            issues += Self.homebrewIssues(for: .missing)
        }

        let merged = Self.mergeCaskApplications(
            applicationItems: applicationItems,
            packageItems: packages,
            caskBundleIdentifiers: caskBundleIdentifiers,
            caskApplicationNames: caskApplicationNames,
            caskReceiptApplicationNames: caskReceiptApplicationNames
        )
        return AppsInventoryResult(items: merged, issues: issues)
    }

    static func parseHomebrew(_ data: Data) -> (items: [AppsInventoryItem], caskBundleIdentifiers: [String: String], caskApplicationNames: [String: String])? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let formulae = root["formulae"] as? [[String: Any]],
              let casks = root["casks"] as? [[String: Any]] else { return nil }
        var items: [AppsInventoryItem] = []
        var caskIDs: [String: String] = [:]
        var caskApps: [String: String] = [:]

        for formula in formulae {
            guard let token = nonEmpty(formula["full_name"] as? String ?? formula["name"] as? String),
                  let installed = formula["installed"] as? [[String: Any]] else { return nil }
            let versions = installed.compactMap { nonEmpty($0["version"] as? String) }
            guard !versions.isEmpty else { return nil }
            let hasRequestMetadata = installed.contains {
                $0["installed_on_request"] is Bool || $0["installed_as_dependency"] is Bool
            }
            let installedOnRequest = installed.contains { ($0["installed_on_request"] as? Bool) == true }
            let isDependency: Bool? = hasRequestMetadata ? !installedOnRequest : nil
            items.append(package(kind: .homebrewFormula, identifier: token, name: token,
                                 version: versions.sorted().joined(separator: ", "),
                                 isDependency: isDependency))
        }

        for cask in casks {
            guard let token = nonEmpty(cask["full_token"] as? String ?? cask["token"] as? String) else { return nil }
            let installedValue = cask["installed"]
            let installedVersions: [String]
            if let string = installedValue as? String, let version = nonEmpty(string) {
                installedVersions = [version]
            } else if let records = installedValue as? [[String: Any]] {
                installedVersions = records.compactMap { nonEmpty($0["version"] as? String) }
            } else if installedValue != nil, !(installedValue is NSNull),
                      let version = nonEmpty(cask["version"] as? String) {
                installedVersions = [version]
            } else {
                // --installed should only return installed casks. A null field is a valid
                // Homebrew representation for a cask that does not report its installed version.
                installedVersions = [nonEmpty(cask["version"] as? String) ?? "—"]
            }
            guard !installedVersions.isEmpty else { return nil }
            let name = (cask["name"] as? [String])?.first.flatMap(nonEmpty) ?? token
            let managerIdentifier = "homebrew:cask:\(token)"
            items.append(package(kind: .homebrewCask, identifier: managerIdentifier, name: name,
                                 version: installedVersions.sorted().joined(separator: ", ")))
            if let bundleID = nonEmpty(cask["bundle"] as? String) {
                let key = bundleID.lowercased()
                if let current = caskIDs[key] {
                    if current != managerIdentifier { caskIDs[key] = "" }
                } else {
                    caskIDs[key] = managerIdentifier
                }
            }
            for appName in caskApplicationArtifactNames(cask["artifacts"]) {
                let key = appName.lowercased()
                if let current = caskApps[key] {
                    if current != managerIdentifier { caskApps[key] = "" }
                } else {
                    caskApps[key] = managerIdentifier
                }
            }
        }
        // Malformed/duplicate manager identities must not reach the unique-key
        // dictionaries used when linking Casks to applications.
        guard Set(items.map(\.id)).count == items.count else { return nil }
        return (items, caskIDs.filter { !$0.value.isEmpty }, caskApps.filter { !$0.value.isEmpty })
    }

    private static func caskApplicationArtifactNames(_ value: Any?) -> Set<String> {
        guard let artifacts = value as? [[String: Any]] else { return [] }
        var names: Set<String> = []
        for artifact in artifacts {
            guard let appArtifact = artifact["app"] else { continue }
            collectApplicationNames(appArtifact, into: &names)
        }
        return names
    }

    private static func collectApplicationNames(_ value: Any, into names: inout Set<String>) {
        if let string = value as? String {
            let name = URL(fileURLWithPath: string).lastPathComponent
            guard name.lowercased().hasSuffix(".app"), name.count > 4 else { return }
            names.insert(name)
            return
        }
        if let values = value as? [Any] {
            values.forEach { collectApplicationNames($0, into: &names) }
        }
    }

    static func mergeCaskApplications(
        applicationItems: [AppsInventoryItem],
        packageItems: [AppsInventoryItem],
        caskBundleIdentifiers: [String: String],
        caskApplicationNames: [String: String] = [:],
        caskReceiptApplicationNames: [String: Set<String>] = [:]
    ) -> [AppsInventoryItem] {
        var mergedApps = applicationItems
        var linkedCasks = Set<String>()
        let caskItems = Dictionary(uniqueKeysWithValues: packageItems.compactMap { item -> (String, AppsInventoryItem)? in
            guard item.kind == .homebrewCask, let identifier = item.managerIdentifier else { return nil }
            return (identifier, item)
        })
        let receiptStates = Dictionary(uniqueKeysWithValues: packageItems.compactMap { item -> (String, AppsCaskReceiptVerification)? in
            guard item.kind == .homebrewCask, let identifier = item.managerIdentifier,
                  let state = item.caskReceiptVerification else { return nil }
            return (identifier, state)
        })
        let bundleIDCounts = Dictionary(grouping: mergedApps, by: { $0.bundleIdentifier.lowercased() })
        for (index, app) in mergedApps.enumerated() {
            let normalizedID = app.bundleIdentifier.lowercased()
            let appName = URL(fileURLWithPath: app.path).lastPathComponent.lowercased()
            let idMatch = caskBundleIdentifiers[normalizedID].flatMap { $0.isEmpty ? nil : $0 }
            let artifactMatch = caskApplicationNames[appName].flatMap { $0.isEmpty ? nil : $0 }
            let receiptMatches = Set(caskReceiptApplicationNames.compactMap { key, names in
                names.contains(appName) ? key : nil
            })
            // Prefer an exact Homebrew Bundle ID when supplied. When Homebrew omits
            // it, require both its declared app artifact and the installed Cask
            // receipt's app artifact. A filename by itself is never enough.
            let managerIdentifier: String?
            if let idMatch, artifactMatch == idMatch {
                managerIdentifier = idMatch
            } else if let artifactMatch, receiptMatches == [artifactMatch] {
                managerIdentifier = artifactMatch
            } else {
                managerIdentifier = nil
            }
            guard let managerIdentifier, !app.bundleIdentifier.isEmpty,
                  bundleIDCounts[normalizedID]?.count == 1 else { continue }
            let matchingApps = mergedApps.filter { candidate in
                let sameBundle = candidate.bundleIdentifier.lowercased() == normalizedID
                let sameName = URL(fileURLWithPath: candidate.path).lastPathComponent.lowercased() == appName
                return sameBundle && sameName
            }
            guard matchingApps.count == 1 else { continue }
            mergedApps[index] = AppsInventoryItem(
                path: app.path, bundleIdentifier: app.bundleIdentifier, displayName: app.displayName,
                version: app.version, sourcePath: app.sourcePath, kind: app.kind,
                managerIdentifier: managerIdentifier, installationManager: .homebrewCask,
                caskReceiptVerification: receiptStates[managerIdentifier],
                installationManagerName: caskItems[managerIdentifier]?.displayName,
                installationManagerVersion: caskItems[managerIdentifier]?.version,
                userProvidedSourceURL: app.userProvidedSourceURL
            )
            linkedCasks.insert(managerIdentifier)
        }
        return mergedApps + packageItems.filter { $0.kind != .homebrewCask || !linkedCasks.contains($0.managerIdentifier ?? "") }
    }

    static func findExecutable(_ name: String, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        var candidates: [URL] = []
        if name == "brew" {
            candidates += ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].map { URL(fileURLWithPath: $0) }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func brewPrefix(for executable: URL) -> URL? {
        let path = executable.standardizedFileURL
        guard path.lastPathComponent == "brew", path.deletingLastPathComponent().lastPathComponent == "bin" else { return nil }
        let prefix = path.deletingLastPathComponent().deletingLastPathComponent()
        guard (try? prefix.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        return prefix
    }

    static func applyingReceiptVerification(_ receipts: [String: AppsCaskReceiptScanner.Receipt], to items: [AppsInventoryItem]) -> [AppsInventoryItem] {
        items.map { item in
            guard item.kind == .homebrewCask, let identifier = item.managerIdentifier else { return item }
            let fullToken = identifier.hasPrefix("homebrew:cask:") ? String(identifier.dropFirst("homebrew:cask:".count)) : identifier
            let token = fullToken.split(separator: "/").last.map(String.init) ?? fullToken
            let verification: AppsCaskReceiptVerification
            if let receipt = receipts[token] {
                let versions = item.version.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                verification = receipt.versionMatchesDirectory
                    && (item.version == "—" || versions.contains(receipt.version)) ? .verified : .stale
            } else {
                verification = .unverified
            }
            return AppsInventoryItem(path: item.path, bundleIdentifier: item.bundleIdentifier, displayName: item.displayName,
                                     version: item.version, sourcePath: item.sourcePath, kind: item.kind,
                                     managerIdentifier: item.managerIdentifier, installationManager: item.installationManager,
                                     caskReceiptVerification: verification,
                                     installationManagerName: item.installationManagerName,
                                     installationManagerVersion: item.installationManagerVersion)
        }
    }

    static func run(executable: URL, arguments: [String], timeout: TimeInterval, maxOutputBytes: Int,
                    environment: [String: String]) -> AppsCommandOutput {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        var processEnvironment = ProcessInfo.processInfo.environment
        processEnvironment.merge(environment) { _, new in new }
        process.environment = processEnvironment
        do { try process.run() } catch {
            return AppsCommandOutput(data: Data(), status: nil, failure: .launch)
        }

        let completion = DispatchSemaphore(value: 0)
        let resultLock = NSLock()
        var result: AppsCommandOutput?
        DispatchQueue.global(qos: .utility).async {
            var data = Data()
            var exceededLimit = false
            while true {
                let chunk = pipe.fileHandleForReading.readData(ofLength: 16 * 1024)
                if chunk.isEmpty { break }
                if data.count + chunk.count > maxOutputBytes {
                    exceededLimit = true
                    process.terminate()
                    break
                }
                data.append(chunk)
            }
            process.waitUntilExit()
            let output = AppsCommandOutput(data: data, status: process.terminationStatus,
                                           failure: exceededLimit ? .outputLimit : nil)
            resultLock.lock(); result = output; resultLock.unlock()
            completion.signal()
        }
        if completion.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return AppsCommandOutput(data: Data(), status: nil, failure: .timeout)
        }
        resultLock.lock(); defer { resultLock.unlock() }
        return result ?? AppsCommandOutput(data: Data(), status: nil, failure: .launch)
    }

    private static func package(kind: AppsInventoryKind, identifier: String, name: String, version: String, isDependency: Bool? = nil) -> AppsInventoryItem {
        AppsInventoryItem(path: "package://\(kind.rawValue)/\(identifier)", bundleIdentifier: "",
                          displayName: name, version: version, sourcePath: kind.managerDisplayName,
                          kind: kind, managerIdentifier: identifier, installationManager: kind,
                          isDependency: isDependency)
    }

    private static func homebrewIssues(for failure: AppsCommandOutput.Failure) -> [AppsInventoryIssue] {
        [.homebrewFormula, .homebrewCask].map { managerIssue($0, failure: failure) }
    }

    private static func managerIssue(_ kind: AppsInventoryKind, failure: AppsCommandOutput.Failure) -> AppsInventoryIssue {
        let key: String
        switch failure {
        case .missing: key = "apps.error.managerMissing"
        case .launch: key = "apps.error.managerFailed"
        case .timeout: key = "apps.error.managerTimeout"
        case .outputLimit: key = "apps.error.managerOutputLimit"
        case .invalid: key = "apps.error.managerInvalid"
        }
        return AppsInventoryIssue(path: "", message: key, kind: kind)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
