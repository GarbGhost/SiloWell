import Foundation
import CryptoKit
import Darwin

enum FileHasher {
    enum HashError: Error {
        case invalidFile
        case fileChanged
    }

    static func sha256(
        at url: URL,
        chunkSize: Int = 1024 * 1024
    ) throws -> String {
        guard chunkSize > 0 else {
            throw HashError.invalidFile
        }

        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            throw HashError.invalidFile
        }
        defer { close(fd) }

        var before = stat()
        guard fstat(fd, &before) == 0,
              (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
        else {
            throw HashError.invalidFile
        }

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        while true {
            let bytesRead = read(fd, &buffer, buffer.count)

            if bytesRead < 0 {
                if errno == EINTR { continue }
                throw HashError.invalidFile
            }

            if bytesRead == 0 { break }

            hasher.update(data: Data(buffer.prefix(bytesRead)))
        }

        var after = stat()
        guard fstat(fd, &after) == 0 else {
            throw HashError.invalidFile
        }

        guard before.st_dev == after.st_dev,
              before.st_ino == after.st_ino,
              before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
        else {
            throw HashError.fileChanged
        }

        return hasher.finalize()
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
