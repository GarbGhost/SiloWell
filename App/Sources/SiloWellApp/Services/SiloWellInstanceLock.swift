import CryptoKit
import Darwin
import Foundation

enum SiloWellInstanceMode {
    case regular
    case isolatedTest
}

enum SiloWellInstanceAcquisition {
    case acquired(SiloWellInstanceLease)
    case alreadyRunning(processIdentifier: pid_t?)
    case failed(String)

    var permitsLaunch: Bool {
        if case .acquired = self { return true }
        return false
    }

    func runtimeContext(using launch: () throws -> DownloadsRuntimeContext) -> DownloadsRuntimeContext? {
        guard permitsLaunch else { return nil }
        return try? launch()
    }
}

/// Holds an advisory lock for the lifetime of one SiloWell process.
/// The regular-mode lock is shared across app copies and bundle identifiers.
final class SiloWellInstanceLease {
    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        _ = flock(descriptor, LOCK_UN)
        _ = close(descriptor)
    }

    static func acquire(
        mode: SiloWellInstanceMode,
        projectRoot: URL,
        regularLockDirectory: URL = URL(fileURLWithPath: "/tmp", isDirectory: true)
    ) -> SiloWellInstanceAcquisition {
        do {
            let target = try lockURL(
                mode: mode,
                projectRoot: projectRoot,
                regularLockDirectory: regularLockDirectory
            )
            return acquire(lockFileURL: target)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func acquire(lockFileURL: URL) -> SiloWellInstanceAcquisition {
        do {
            let lockURL = lockFileURL.standardizedFileURL
            let descriptor = open(
                lockURL.path,
                O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,
                mode_t(S_IRUSR | S_IWUSR)
            )
            guard descriptor >= 0 else {
                throw LockError.systemCall("open", errno)
            }

            var info = stat()
            guard fstat(descriptor, &info) == 0 else {
                let code = errno
                _ = close(descriptor)
                throw LockError.systemCall("fstat", code)
            }
            guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  info.st_uid == getuid(),
                  info.st_nlink == 1 else {
                _ = close(descriptor)
                throw LockError.unsafeLockFile(lockURL.path)
            }
            guard fchmod(descriptor, mode_t(S_IRUSR | S_IWUSR)) == 0 else {
                let code = errno
                _ = close(descriptor)
                throw LockError.systemCall("fchmod", code)
            }

            while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                if errno == EINTR { continue }
                let code = errno
                if code == EWOULDBLOCK || code == EAGAIN {
                    let processIdentifier = readOwnerProcessIdentifier(from: descriptor)
                    _ = close(descriptor)
                    return .alreadyRunning(processIdentifier: processIdentifier)
                }
                _ = close(descriptor)
                throw LockError.systemCall("flock", code)
            }

            writeOwnerProcessIdentifier(getpid(), to: descriptor)
            return .acquired(SiloWellInstanceLease(descriptor: descriptor))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func lockURL(
        mode: SiloWellInstanceMode,
        projectRoot: URL,
        regularLockDirectory: URL = URL(fileURLWithPath: "/tmp", isDirectory: true)
    ) throws -> URL {
        switch mode {
        case .regular:
            return regularLockDirectory
                .appendingPathComponent("silowell-instance-\(getuid()).lock", isDirectory: false)
                .standardizedFileURL
        case .isolatedTest:
            let project = projectRoot.standardizedFileURL
            guard project.resolvingSymlinksInPath().standardizedFileURL == project else {
                throw LockError.unsafeProjectRoot(project.path)
            }
            let sandboxRoot = project
                .appendingPathComponent("Tests/DownloadsSandbox", isDirectory: true)
                .standardizedFileURL
            let temporaryRoot = sandboxRoot.appendingPathComponent("Temp", isDirectory: true)
            try validateNoSymlinks(from: project, through: temporaryRoot)
            try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
            try validateNoSymlinks(from: project, through: temporaryRoot)

            let identity = Data(project.path.utf8)
            let digest = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
            let resolvedTemporaryRoot = temporaryRoot.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedTemporaryRoot == temporaryRoot else {
                throw LockError.unsafeProjectRoot(temporaryRoot.path)
            }
            return temporaryRoot
                .appendingPathComponent("silowell-test-instance-\(digest).lock", isDirectory: false)
                .standardizedFileURL
        }
    }

    private static func validateNoSymlinks(from root: URL, through target: URL) throws {
        let root = root.standardizedFileURL
        let target = target.standardizedFileURL
        guard target.path.hasPrefix(root.path + "/"),
              !target.pathComponents.contains("..") else {
            throw LockError.unsafeProjectRoot(target.path)
        }
        var current = root
        for component in target.pathComponents.dropFirst(root.pathComponents.count) {
            current.appendPathComponent(component)
            var info = stat()
            if lstat(current.path, &info) == 0,
               (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK) {
                throw LockError.unsafeProjectRoot(current.path)
            }
        }
    }

    private static func writeOwnerProcessIdentifier(_ processIdentifier: pid_t, to descriptor: Int32) {
        let data = Data("\(processIdentifier)\n".utf8)
        _ = ftruncate(descriptor, 0)
        data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            _ = pwrite(descriptor, baseAddress, bytes.count, 0)
        }
    }

    private static func readOwnerProcessIdentifier(from descriptor: Int32) -> pid_t? {
        var bytes = [CChar](repeating: 0, count: 32)
        let count = pread(descriptor, &bytes, bytes.count - 1, 0)
        guard count > 0 else { return nil }
        let value = String(cString: bytes).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Int32(value), parsed > 0 else { return nil }
        return pid_t(parsed)
    }

    private enum LockError: LocalizedError {
        case systemCall(String, Int32)
        case unsafeLockFile(String)
        case unsafeProjectRoot(String)

        var errorDescription: String? {
            switch self {
            case .systemCall(let operation, let code):
                "Не удалось получить блокировку экземпляра SiloWell (\(operation), errno \(code))."
            case .unsafeLockFile(let path):
                "Файл блокировки SiloWell небезопасен: \(path)"
            case .unsafeProjectRoot(let path):
                "Путь блокировки тестового режима небезопасен: \(path)"
            }
        }
    }
}
