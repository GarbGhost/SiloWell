import Foundation
import Darwin

/// Read-only package validation used by watcher readiness and category counts.
/// The Python Engine repeats structural and content checks before atomic rename.
enum AppBundleInspector {
    struct Snapshot: Equatable {
        let identifier: String
        let signature: String
        let byteCount: Int64
    }

    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    static func snapshot(at url: URL) throws -> Snapshot {
        let root = url.standardizedFileURL
        guard root.pathExtension.caseInsensitiveCompare("app") == .orderedSame else {
            throw InspectionError.invalidBundle
        }
        let rootFD = open(root.path, directoryFlags)
        guard rootFD >= 0 else { throw InspectionError.invalidBundle }
        defer { close(rootFD) }

        var rootStat = stat()
        guard fstat(rootFD, &rootStat) == 0,
              (rootStat.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            throw InspectionError.invalidBundle
        }
        try validateBundleMetadata(rootFD: rootFD)
        var entries: [String] = []
        var totalBytes: Int64 = 0
        try appendMetadata(fd: rootFD, relative: "", entries: &entries, totalBytes: &totalBytes)

        var finalFDStat = stat()
        var finalPathStat = stat()
        guard fstat(rootFD, &finalFDStat) == 0,
              lstat(root.path, &finalPathStat) == 0,
              sameObject(rootStat, finalFDStat), sameObject(rootStat, finalPathStat),
              sameMetadata(rootStat, finalFDStat) else {
            throw InspectionError.changedDuringInspection
        }
        return Snapshot(identifier: "\(rootStat.st_dev):\(rootStat.st_ino)",
                        signature: entries.joined(separator: "\n"), byteCount: totalBytes)
    }

    static func isValid(at url: URL) -> Bool { (try? snapshot(at: url)) != nil }

    private static func validateBundleMetadata(rootFD: Int32) throws {
        let contentsFD = openat(rootFD, "Contents", directoryFlags)
        guard contentsFD >= 0 else { throw InspectionError.invalidBundle }
        defer { close(contentsFD) }

        let infoFD = openat(contentsFD, "Info.plist", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard infoFD >= 0 else { throw InspectionError.invalidBundle }
        defer { close(infoFD) }
        var infoBefore = stat()
        guard fstat(infoFD, &infoBefore) == 0,
              (infoBefore.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              infoBefore.st_size <= 8 * 1024 * 1024 else {
            throw InspectionError.invalidBundle
        }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(infoFD, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw InspectionError.invalidBundle
            }
            if count == 0 { break }
            bytes.append(contentsOf: buffer.prefix(count))
            guard bytes.count <= 8 * 1024 * 1024 else { throw InspectionError.invalidBundle }
        }
        var infoAfter = stat()
        guard fstat(infoFD, &infoAfter) == 0, sameMetadata(infoBefore, infoAfter) else {
            throw InspectionError.changedDuringInspection
        }
        guard let info = try PropertyListSerialization.propertyList(from: bytes, options: [], format: nil) as? [String: Any],
              info["CFBundlePackageType"] as? String == "APPL",
              let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty, executable != ".", executable != "..",
              !executable.contains("/"), !executable.contains("\\") else {
            throw InspectionError.invalidBundle
        }

        let macOSFD = openat(contentsFD, "MacOS", directoryFlags)
        guard macOSFD >= 0 else { throw InspectionError.invalidBundle }
        defer { close(macOSFD) }
        let executableFD = executable.withCString {
            openat(macOSFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard executableFD >= 0 else { throw InspectionError.invalidBundle }
        defer { close(executableFD) }
        var executableStat = stat()
        guard fstat(executableFD, &executableStat) == 0,
              (executableStat.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              executableStat.st_mode & mode_t(0o111) != 0 else {
            throw InspectionError.invalidBundle
        }
    }

    private static func appendMetadata(fd: Int32, relative: String,
                                       entries: inout [String], totalBytes: inout Int64) throws {
        var directoryBefore = stat()
        guard fstat(fd, &directoryBefore) == 0,
              (directoryBefore.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            throw InspectionError.invalidBundle
        }
        let duplicateFD = dup(fd)
        guard duplicateFD >= 0, let directory = fdopendir(duplicateFD) else {
            if duplicateFD >= 0 { close(duplicateFD) }
            throw InspectionError.invalidBundle
        }
        defer { closedir(directory) }

        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                    String(cString: $0)
                }
            }
            if name != "." && name != ".." { names.append(name) }
        }
        names.sort { ($0.lowercased(), $0) < ($1.lowercased(), $1) }

        for name in names {
            guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
                throw InspectionError.invalidBundle
            }
            let path = relative.isEmpty ? name : relative + "/" + name
            var before = stat()
            let statResult = name.withCString { fstatat(fd, $0, &before, AT_SYMLINK_NOFOLLOW) }
            guard statResult == 0 else { throw InspectionError.changedDuringInspection }
            let kind = before.st_mode & mode_t(S_IFMT)
            let prefix = "\(path)|\(before.st_mode)|\(before.st_size)|\(before.st_mtimespec.tv_sec):\(before.st_mtimespec.tv_nsec)|\(before.st_ctimespec.tv_sec):\(before.st_ctimespec.tv_nsec)|\(before.st_dev):\(before.st_ino)"
            if kind == mode_t(S_IFDIR) {
                let childFD = name.withCString { openat(fd, $0, directoryFlags) }
                guard childFD >= 0 else { throw InspectionError.changedDuringInspection }
                defer { close(childFD) }
                var opened = stat()
                guard fstat(childFD, &opened) == 0, sameObject(before, opened), sameMetadata(before, opened) else {
                    throw InspectionError.changedDuringInspection
                }
                entries.append("D|" + prefix)
                try appendMetadata(fd: childFD, relative: path, entries: &entries, totalBytes: &totalBytes)
                var after = stat()
                guard fstat(childFD, &after) == 0, sameMetadata(opened, after) else {
                    throw InspectionError.changedDuringInspection
                }
            } else if kind == mode_t(S_IFREG) {
                guard before.st_size >= 0 else { throw InspectionError.invalidBundle }
                entries.append("F|" + prefix)
                let sum = totalBytes.addingReportingOverflow(Int64(before.st_size))
                guard !sum.overflow else { throw InspectionError.invalidBundle }
                totalBytes = sum.partialValue
            } else if kind == mode_t(S_IFLNK) {
                guard let target = readLink(at: name, relativeTo: fd), linkStaysInside(target, relativePath: path) else {
                    throw InspectionError.externalSymbolicLink
                }
                entries.append("L|" + prefix + "|" + target)
            } else {
                throw InspectionError.invalidBundle
            }
            var after = stat()
            guard name.withCString({ fstatat(fd, $0, &after, AT_SYMLINK_NOFOLLOW) }) == 0,
                  sameMetadata(before, after) else {
                throw InspectionError.changedDuringInspection
            }
        }
        var directoryAfter = stat()
        guard fstat(fd, &directoryAfter) == 0, sameMetadata(directoryBefore, directoryAfter) else {
            throw InspectionError.changedDuringInspection
        }
    }

    private static func readLink(at name: String, relativeTo fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = name.withCString { readlinkat(fd, $0, &buffer, buffer.count) }
        guard length > 0, length < buffer.count else { return nil }
        return String(decoding: buffer[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func linkStaysInside(_ target: String, relativePath: String) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.contains("\0") else { return false }
        var components = relativePath.split(separator: "/").dropLast().map(String.init)
        for component in target.split(separator: "/", omittingEmptySubsequences: false) {
            switch component {
            case "", ".": continue
            case "..":
                guard !components.isEmpty else { return false }
                components.removeLast()
            default: components.append(String(component))
            }
        }
        return !components.isEmpty
    }

    private static func sameObject(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino && lhs.st_mode == rhs.st_mode
    }

    private static func sameMetadata(_ lhs: stat, _ rhs: stat) -> Bool {
        sameObject(lhs, rhs) && lhs.st_size == rhs.st_size
            && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec
            && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
            && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec
            && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }

    private enum InspectionError: Error {
        case invalidBundle
        case externalSymbolicLink
        case changedDuringInspection
    }
}
