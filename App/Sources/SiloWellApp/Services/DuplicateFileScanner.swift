import Foundation
import CryptoKit
import Darwin

struct DuplicateFileGroup: Identifiable {
    let digest: String
    let files: [URL]
    let size: Int64

    var id: String { digest }
}

struct DuplicateScanResult {
    let groups: [DuplicateFileGroup]
    let examinedFileCount: Int
    let unreadableFileCount: Int
}

/// Finds byte-for-byte duplicates among explicitly supplied files or within
/// SiloWell-managed Downloads locations. This type only reads files; it never
/// moves, renames, replaces, or deletes them.
enum DuplicateFileScanner {
    static let managedCategoryNames: Set<String> = loadManagedCategoryNames()

    private static func loadManagedCategoryNames() -> Set<String> {
        guard let resourceURL = Bundle.module.url(
            forResource: "managed_categories",
            withExtension: "json"
        ) else {
            fatalError("SwiftPM resource managed_categories.json is missing")
        }
        do {
            let names = try JSONDecoder().decode([String].self, from: Data(contentsOf: resourceURL))
            guard names.count == 9, Set(names).count == names.count, names.last == "Остальное" else {
                fatalError("SwiftPM resource managed_categories.json must contain the nine unique managed categories")
            }
            return Set(names)
        } catch {
            fatalError("Could not load SwiftPM resource managed_categories.json: \(error)")
        }
    }

    private struct OpenFile {
        let descriptor: Int32
        let url: URL
        let size: Int64
    }

    /// The callback is an internal deterministic race seam used only by tests.
    /// All traversal after opening the root is relative to its held descriptor.
    static func scan(
        in downloadsDirectory: URL,
        beforeOpeningCategory: ((URL) -> Void)? = nil
    ) -> DuplicateScanResult {
        let rootFD = open(downloadsDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return scan([], initialUnreadableFileCount: 1) }
        defer { close(rootFD) }

        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0,
              (rootInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            return scan([], initialUnreadableFileCount: 1)
        }

        guard let rootNames = directoryEntryNames(descriptor: rootFD) else {
            return scan([], initialUnreadableFileCount: 1)
        }

        struct FileCandidate {
            let url: URL
            let size: Int64
            let parentFD: Int32
            let name: String
            let expectedInfo: stat
        }

        var openCategoryFDs: [Int32] = []
        defer { openCategoryFDs.forEach { close($0) } }

        var candidates: [FileCandidate] = []
        var unreadableFileCount = 0

        for name in rootNames {
            var entryInfo = stat()
            guard statAt(rootFD, name: name, into: &entryInfo) == 0 else {
                unreadableFileCount += 1
                continue
            }
            guard (entryInfo.st_flags & UInt32(UF_HIDDEN)) == 0 else { continue }
            let entryType = entryInfo.st_mode & mode_t(S_IFMT)
            if entryType == mode_t(S_IFREG) {
                guard entryInfo.st_size >= 0 else {
                    unreadableFileCount += 1
                    continue
                }
                candidates.append(FileCandidate(
                    url: downloadsDirectory.appendingPathComponent(name),
                    size: Int64(entryInfo.st_size),
                    parentFD: rootFD,
                    name: name,
                    expectedInfo: entryInfo
                ))
                continue
            }
            guard entryType == mode_t(S_IFDIR), managedCategoryNames.contains(name) else {
                continue
            }

            let categoryURL = downloadsDirectory.appendingPathComponent(name, isDirectory: true)
            beforeOpeningCategory?(categoryURL)

            // openat anchors resolution to the already-open root, and
            // O_NOFOLLOW rejects a category swapped to a symbolic link.
            let categoryFD = name.withCString {
                openat(rootFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard categoryFD >= 0 else {
                unreadableFileCount += 1
                continue
            }
            openCategoryFDs.append(categoryFD)

            var openedCategoryInfo = stat()
            guard fstat(categoryFD, &openedCategoryInfo) == 0,
                  (openedCategoryInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
                  openedCategoryInfo.st_dev == entryInfo.st_dev,
                  openedCategoryInfo.st_ino == entryInfo.st_ino,
                  let categoryNames = directoryEntryNames(descriptor: categoryFD) else {
                unreadableFileCount += 1
                continue
            }

            for childName in categoryNames {
                var childInfo = stat()
                guard statAt(categoryFD, name: childName, into: &childInfo) == 0 else {
                    unreadableFileCount += 1
                    continue
                }
                guard (childInfo.st_flags & UInt32(UF_HIDDEN)) == 0 else { continue }
                guard (childInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                      childInfo.st_size >= 0 else {
                    continue
                }
                candidates.append(FileCandidate(
                    url: categoryURL.appendingPathComponent(childName),
                    size: Int64(childInfo.st_size),
                    parentFD: categoryFD,
                    name: childName,
                    expectedInfo: childInfo
                ))
            }
        }

        // Only open & hash files whose byte size appears at least twice — keeps at most 1 file FD open at a time.
        let examinedFileCount = candidates.count
        let candidatesBySize = Dictionary(grouping: candidates, by: \.size)
        var urlsByDigest: [String: [URL]] = [:]
        var sizeByDigest: [String: Int64] = [:]

        for (size, matchingSize) in candidatesBySize where matchingSize.count > 1 {
            for candidate in matchingSize {
                guard let opened = openRegularFile(
                    parentFD: candidate.parentFD,
                    name: candidate.name,
                    expectedInfo: candidate.expectedInfo,
                    url: candidate.url
                ) else {
                    unreadableFileCount += 1
                    continue
                }
                defer { close(opened.descriptor) }
                do {
                    let digest = try sha256(descriptor: opened.descriptor)
                    urlsByDigest[digest, default: []].append(opened.url)
                    sizeByDigest[digest] = size
                } catch {
                    unreadableFileCount += 1
                }
            }
        }

        let groups = urlsByDigest.compactMap { digest, files -> DuplicateFileGroup? in
            guard files.count > 1 else { return nil }
            return DuplicateFileGroup(
                digest: digest,
                files: files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
                size: sizeByDigest[digest] ?? 0
            )
        }.sorted { $0.files[0].path.localizedStandardCompare($1.files[0].path) == .orderedAscending }

        return DuplicateScanResult(
            groups: groups,
            examinedFileCount: examinedFileCount,
            unreadableFileCount: unreadableFileCount
        )
    }

    static func scan(_ urls: [URL]) -> DuplicateScanResult {
        scan(urls, initialUnreadableFileCount: 0)
    }

    private static func directoryEntryNames(descriptor: Int32) -> [String]? {
        let duplicateFD = dup(descriptor)
        guard duplicateFD >= 0, let directory = fdopendir(duplicateFD) else {
            if duplicateFD >= 0 { close(duplicateFD) }
            return nil
        }
        defer { closedir(directory) }

        var names: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." || name.hasPrefix(".") { continue }
            names.append(name)
        }
        return errno == 0 ? names : nil
    }

    private static func statAt(_ directoryFD: Int32, name: String, into info: inout stat) -> Int32 {
        name.withCString { fstatat(directoryFD, $0, &info, AT_SYMLINK_NOFOLLOW) }
    }

    private static func openRegularFile(
        parentFD: Int32,
        name: String,
        expectedInfo: stat,
        url: URL
    ) -> OpenFile? {
        let fileFD = name.withCString {
            openat(parentFD, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fileFD >= 0 else { return nil }
        var openedInfo = stat()
        guard fstat(fileFD, &openedInfo) == 0,
              (openedInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              openedInfo.st_dev == expectedInfo.st_dev,
              openedInfo.st_ino == expectedInfo.st_ino,
              openedInfo.st_size >= 0 else {
            close(fileFD)
            return nil
        }
        return OpenFile(descriptor: fileFD, url: url, size: Int64(openedInfo.st_size))
    }

    private static func scan(openFiles: [OpenFile], initialUnreadableFileCount: Int) -> DuplicateScanResult {
        let candidatesBySize = Dictionary(grouping: openFiles, by: \.size)
        let examinedFileCount = openFiles.count
        var unreadableFileCount = initialUnreadableFileCount
        var urlsByDigest: [String: [URL]] = [:]
        var sizeByDigest: [String: Int64] = [:]

        for (size, candidates) in candidatesBySize where candidates.count > 1 {
            for candidate in candidates {
                do {
                    let digest = try sha256(descriptor: candidate.descriptor)
                    urlsByDigest[digest, default: []].append(candidate.url)
                    sizeByDigest[digest] = size
                } catch {
                    unreadableFileCount += 1
                }
            }
        }

        let groups = urlsByDigest.compactMap { digest, files -> DuplicateFileGroup? in
            guard files.count > 1 else { return nil }
            return DuplicateFileGroup(
                digest: digest,
                files: files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
                size: sizeByDigest[digest] ?? 0
            )
        }.sorted { $0.files[0].path.localizedStandardCompare($1.files[0].path) == .orderedAscending }

        return DuplicateScanResult(
            groups: groups,
            examinedFileCount: examinedFileCount,
            unreadableFileCount: unreadableFileCount
        )
    }

    private static func sha256(descriptor: Int32) throws -> String {
        var before = stat()
        guard fstat(descriptor, &before) == 0,
              (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw FileHasher.HashError.invalidFile
        }

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw FileHasher.HashError.invalidFile
            }
            if count == 0 { break }
            hasher.update(data: Data(buffer.prefix(count)))
        }

        var after = stat()
        guard fstat(descriptor, &after) == 0,
              before.st_dev == after.st_dev,
              before.st_ino == after.st_ino,
              before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw FileHasher.HashError.fileChanged
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func scan(_ urls: [URL], initialUnreadableFileCount: Int) -> DuplicateScanResult {
        var candidatesBySize: [Int64: [URL]] = [:]
        var unreadableFileCount = initialUnreadableFileCount

        for url in urls {
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                unreadableFileCount += 1
                continue
            }
            guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_size >= 0 else { continue }
            candidatesBySize[Int64(info.st_size), default: []].append(url)
        }

        let examinedFileCount = candidatesBySize.values.reduce(0) { $0 + $1.count }
        var urlsByDigest: [String: [URL]] = [:]
        var sizeByDigest: [String: Int64] = [:]
        for (size, candidates) in candidatesBySize where candidates.count > 1 {
            for url in candidates {
                do {
                    let digest = try FileHasher.sha256(at: url)
                    urlsByDigest[digest, default: []].append(url)
                    sizeByDigest[digest] = size
                } catch {
                    unreadableFileCount += 1
                }
            }
        }

        let groups = urlsByDigest.compactMap { digest, files -> DuplicateFileGroup? in
            guard files.count > 1 else { return nil }
            return DuplicateFileGroup(
                digest: digest,
                files: files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
                size: sizeByDigest[digest] ?? 0
            )
        }.sorted { $0.files[0].path.localizedStandardCompare($1.files[0].path) == .orderedAscending }

        return DuplicateScanResult(groups: groups, examinedFileCount: examinedFileCount, unreadableFileCount: unreadableFileCount)
    }
}
