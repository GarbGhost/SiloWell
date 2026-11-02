import Darwin
import Foundation

/// Uses the same persistent inode and flock protocol as Engine/operation_lock.py.
/// Never unlink this file: doing so would split ownership across two inodes.
final class DownloadsMigrationOperationLease {
    enum Failure: Error, Equatable {
        case busy
        case unsafeLock
        case system(Int32)
    }

    static var productionURL: URL {
        URL(fileURLWithPath: "/tmp/silowell-downloads-engine-operations-\(getuid()).lock")
    }

    private let descriptor: Int32

    init(lockURL: URL = DownloadsMigrationOperationLease.productionURL) throws {
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw Failure.system(errno) }
        do {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw Failure.system(errno) }
            guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  info.st_uid == getuid(), info.st_nlink == 1 else {
                throw Failure.unsafeLock
            }
            guard fchmod(fd, mode_t(0o600)) == 0 else { throw Failure.system(errno) }
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                let code = errno
                if code == EINTR { continue }
                if code == EAGAIN || code == EWOULDBLOCK { throw Failure.busy }
                throw Failure.system(code)
            }
            var named = stat()
            guard lstat(lockURL.path, &named) == 0,
                  named.st_dev == info.st_dev, named.st_ino == info.st_ino,
                  named.st_nlink == 1 else { throw Failure.unsafeLock }
        } catch {
            _ = close(fd)
            throw error
        }
        descriptor = fd
    }

    deinit {
        _ = flock(descriptor, LOCK_UN)
        _ = close(descriptor)
    }
}

/// Deliberately closed until a verifiable cross-version cutover is implemented.
/// Holding both locks cannot establish quiescence of pre-operation-lock Engines.
/// No process-list check, Boolean acknowledgement, or unlocked preflight may
/// substitute for that missing guarantee.
struct ProductionDownloadsMigrationSafetyGate: DownloadsDataMigrationSafetyGate {
    enum Failure: Error, Equatable {
        case legacyEngineQuiescenceUnproven
    }

    // Strong ownership preserves the existing cross-version app lock throughout
    // admission and the migration closure, once admission can safely be enabled.
    let instanceLease: SiloWellInstanceLease
    var operationLockURL = DownloadsMigrationOperationLease.productionURL

    func withQuiescentDownloads<T>(_ operation: () throws -> T) throws -> T {
        try withExtendedLifetime(instanceLease) {
            let operationLease = try DownloadsMigrationOperationLease(lockURL: operationLockURL)
            return try withExtendedLifetime(operationLease) {
                // Old Python processes inherit neither the CLOEXEC instance
                // lease nor the new operation lock. Never execute the closure.
                throw Failure.legacyEngineQuiescenceUnproven
            }
        }
    }
}
