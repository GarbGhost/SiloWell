import Foundation
import Darwin

struct DownloadsCategoryFileStatistics: Equatable {
    let fileCount: Int
    let totalBytes: Int64

    var summary: String { summary(locale: Locale(identifier: "ru")) }

    func summary(locale: Locale) -> String {
        "\(SiloWellLocalization.fileCount(fileCount, locale: locale)) · \(SiloWellLocalization.bytes(totalBytes, locale: locale))"
    }
}

enum DownloadsCategoryStatistics {
    static func collect(root: URL, categories: [DownloadsCategory]) -> [String: DownloadsCategoryFileStatistics] {
        var result: [String: DownloadsCategoryFileStatistics] = [:]
        for category in categories {
            result[category.name] = statistics(root: root, category: category)
        }
        return result
    }

    static func statistics(root: URL, category: DownloadsCategory) -> DownloadsCategoryFileStatistics {
        let empty = DownloadsCategoryFileStatistics(fileCount: 0, totalBytes: 0)
        guard isSafeCategoryName(category.name),
              let directory = existingDirectory(root: root, category: category),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return empty
        }

        var count = 0
        var bytes: Int64 = 0
        for name in entries {
            if name.hasPrefix(".") { continue }
            let fileURL = directory.appendingPathComponent(name, isDirectory: false)
            var metadata = stat()
            guard lstat(fileURL.path, &metadata) == 0 else { continue }
            if (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) {
                count += 1
                bytes += Int64(metadata.st_size)
                continue
            }
            guard category.name == "Программы",
                  fileURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
                  let package = try? AppBundleInspector.snapshot(at: fileURL) else { continue }
            count += 1
            bytes += package.byteCount
        }
        return DownloadsCategoryFileStatistics(fileCount: count, totalBytes: bytes)
    }

    static func existingDirectory(root: URL, category: DownloadsCategory) -> URL? {
        guard isSafeCategoryName(category.name) else { return nil }
        let normalizedRoot = root.standardizedFileURL
        let directory = normalizedRoot.appendingPathComponent(category.name, isDirectory: true).standardizedFileURL
        guard directory.deletingLastPathComponent() == normalizedRoot else { return nil }

        var rootMetadata = stat()
        guard lstat(normalizedRoot.path, &rootMetadata) == 0,
              (rootMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { return nil }
        var categoryMetadata = stat()
        guard lstat(directory.path, &categoryMetadata) == 0,
              (categoryMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { return nil }
        return directory
    }

    private static func isSafeCategoryName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
    }
}
