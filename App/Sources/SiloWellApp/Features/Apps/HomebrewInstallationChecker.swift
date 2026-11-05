import Foundation
import Darwin

enum HomebrewCheckResult: Equatable, Sendable {
    case checking
    case missing
    case installed(version: String, path: String)
    case broken
}

enum HomebrewCheckPolicy {
    static func result(isSyntheticReview: Bool, syntheticResult: HomebrewCheckResult,
                       liveCheck: () -> HomebrewCheckResult) -> HomebrewCheckResult {
        isSyntheticReview ? syntheticResult : liveCheck()
    }
}

/// Read-only Homebrew probe. It resolves known locations and safe PATH entries,
/// then invokes only `brew --version` (never a shell command).
struct HomebrewInstallationChecker: Sendable {
    static let installCommand = #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#
    typealias Runner = @Sendable (URL, TimeInterval) -> (Int32, String)?

    var environment: [String: String] = ProcessInfo.processInfo.environment
    var timeout: TimeInterval = 4
    var fixedPaths: [String] = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
    var runner: Runner? = nil

    private struct Candidate {
        let commandURL: URL
        let executableURL: URL
        let trustedRoot: URL
    }

    func check() -> HomebrewCheckResult {
        let discovery = candidatesWithRoots()
        let discovered = discovery.candidates
        guard !discovered.isEmpty else { return discovery.incomplete ? .broken : .missing }
        guard let candidate = discovered.first(where: { Self.isSafeExecutable($0.executableURL, within: $0.trustedRoot) }) else {
            return .broken
        }
        guard let (status, output) = (runner ?? Self.runVersion)(candidate.executableURL, timeout), status == 0,
              let version = Self.version(in: output) else { return .broken }
        return .installed(version: version, path: candidate.commandURL.path)
    }

    func candidates() -> [URL] {
        candidatesWithRoots()
            .candidates
            .filter { Self.isSafeExecutable($0.executableURL, within: $0.trustedRoot) }
            .map(\.commandURL)
    }

    func candidatePaths() -> [URL] {
        candidatesWithRoots().candidates.map(\.commandURL)
    }

    private func candidatesWithRoots() -> (candidates: [Candidate], incomplete: Bool) {
        var entries = fixedPaths.map { path -> (URL, URL) in
            let url = URL(fileURLWithPath: path).standardizedFileURL
            return (url, Self.fixedPathTrustedRoot(for: url))
        }
        if let path = environment["PATH"] {
            entries.append(contentsOf: path.split(separator: ":").map { component in
                let directory = URL(fileURLWithPath: String(component), isDirectory: true).standardizedFileURL
                let url = directory.appendingPathComponent("brew")
                return (url, Self.trustedRoot(for: directory))
            })
        }
        var seen = Set<String>()
        var incomplete = false
        let candidates: [Candidate] = entries.compactMap { url, root in
            var info = stat()
            guard seen.insert(url.path).inserted else { return nil }
            guard lstat(url.path, &info) == 0 else {
                // Access/IO errors cannot prove that Homebrew is absent.
                if errno != ENOENT && errno != ENOTDIR { incomplete = true }
                return nil
            }
            return Candidate(commandURL: url, executableURL: url.resolvingSymlinksInPath().standardizedFileURL,
                             trustedRoot: root)
        }
        return (candidates, incomplete)
    }

    private static func trustedRoot(for url: URL) -> URL {
        for prefix in ["/opt/homebrew", "/usr/local"] where url.path == prefix || url.path.hasPrefix(prefix + "/") {
            return URL(fileURLWithPath: prefix, isDirectory: true)
        }
        return url
    }

    private static func fixedPathTrustedRoot(for url: URL) -> URL {
        for prefix in ["/opt/homebrew", "/usr/local"] where url.path == prefix || url.path.hasPrefix(prefix + "/") {
            return URL(fileURLWithPath: prefix, isDirectory: true)
        }
        return url.deletingLastPathComponent().standardizedFileURL
    }

    static func version(in output: String) -> String? {
        guard let range = output.range(of: #"Homebrew\s+([0-9]+(?:\.[0-9]+)+)"#, options: .regularExpression) else { return nil }
        let match = String(output[range])
        return match.split(whereSeparator: { $0 == " " || $0 == "\t" }).last.map(String.init)
    }

    private static func isSafeExecutable(_ url: URL, within trustedRoot: URL) -> Bool {
        let path = url.path
        guard path.hasPrefix("/"), url.lastPathComponent == "brew" else { return false }
        let root = trustedRoot.standardizedFileURL
        guard root.resolvingSymlinksInPath().standardizedFileURL == root,
              path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/") else { return false }
        var cursor = URL(fileURLWithPath: "/")
        for component in url.pathComponents.dropFirst() {
            cursor.appendPathComponent(component)
            var info = stat()
            guard lstat(cursor.path, &info) == 0, (info.st_mode & S_IFMT) != S_IFLNK else { return false }
        }
        guard FileManager.default.isExecutableFile(atPath: path) else { return false }
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func runVersion(_ executable: URL, _ timeout: TimeInterval) -> (Int32, String)? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = ["--version"]
        process.standardOutput = pipe
        process.standardError = pipe

        let lock = NSLock()
        var data = Data()
        let readDone = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            lock.lock()
            if !chunk.isEmpty && data.count < 32_768 { data.append(chunk.prefix(32_768 - data.count)) }
            lock.unlock()
            if chunk.isEmpty { readDone.signal() }
        }
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        let exited = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async { process.waitUntilExit(); exited.signal() }
        let result: (Int32, String)?
        if exited.wait(timeout: .now() + timeout) == .success {
            _ = readDone.wait(timeout: .now() + 0.2)
            pipe.fileHandleForReading.readabilityHandler = nil
            lock.lock(); let captured = data; lock.unlock()
            result = (process.terminationStatus, String(decoding: captured, as: UTF8.self))
        } else {
            process.terminate()
            _ = exited.wait(timeout: .now() + 0.5)
            pipe.fileHandleForReading.readabilityHandler = nil
            result = nil
        }
        return result
    }
}
