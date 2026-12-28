import CryptoKit
import Darwin
import Foundation
import ImageIO

/// Pure-Swift, zero-dependency replacement for the Python `Engine/` sorter.
///
/// Keeps full compatibility with the existing `sort_history.jsonl` schema and
/// CLI contract used by `SortEngineClient`, so clean Macs never trigger the
/// macOS `python3` / Xcode Command Line Tools prompt.
enum NativeSortEngine {
    static let managedCategories: [String] = [
        "Программы",
        "Изображения",
        "Документы",
        "Архивы",
        "Торренты",
        "Видео",
        "Аудио",
        "Код",
        "Остальное",
    ]

    static let managedCategorySet = Set(managedCategories)

    private static let categoryExtensions: [(String, Set<String>)] = [
        ("Программы", ["dmg", "pkg", "app", "appimage", "exe", "msi", "deb", "rpm", "apk", "aab", "ipa", "xip", "iso"]),
        ("Изображения", ["png", "jpg", "jpeg", "jfif", "heic", "heif", "webp", "gif", "apng", "svg", "svgz", "tiff", "tif", "bmp", "avif", "jxl", "dng", "cr2", "cr3", "nef", "arw", "raf", "psd", "psb", "ico", "icns"]),
        ("Документы", ["pdf", "doc", "docx", "txt", "rtf", "pages", "numbers", "key", "xls", "xlsx", "ppt", "pptx", "csv", "tsv", "epub", "md", "odt", "ods", "odp", "webarchive"]),
        ("Архивы", ["zip", "rar", "7z", "tar", "gz", "bz2", "xz", "zst", "tgz", "tbz", "txz", "lz", "lzma", "lz4", "br", "cab", "z", "sit", "sitx"]),
        ("Торренты", ["torrent"]),
        ("Видео", ["mp4", "mov", "mkv", "avi", "webm", "m4v", "mpg", "mpeg", "mpe", "wmv", "flv", "f4v", "ts", "mts", "m2ts", "3gp", "ogv", "vob", "mxf", "asf"]),
        ("Аудио", ["mp3", "wav", "flac", "aac", "m4a", "ogg", "opus", "aiff", "aif", "wma", "alac", "mid", "midi", "amr", "ape"]),
        ("Код", ["py", "js", "jsx", "ts", "tsx", "json", "sh", "bash", "zsh", "html", "css", "scss", "go", "rs", "swift", "yaml", "yml", "toml", "xml", "sql", "ipynb", "java", "kt", "c", "h", "cpp", "hpp", "rb", "php", "pl", "lua", "r"]),
    ]

    private static let temporaryExtensions: Set<String> = [
        "crdownload", "download", "part", "tmp",
    ]

    private static let dateImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "jfif", "heic", "heif", "webp", "gif", "tiff", "tif", "avif", "dng", "cr2", "cr3", "nef", "arw", "raf",
    ]

    private static let inProcessLock = NSRecursiveLock()
    private static let maxPreviewHashBytes: Int64 = 128 * 1024 * 1024 // 128 MB
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoWhole: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    // MARK: - Public Entry Point

    static func execute(
        arguments: [String],
        downloadsDirectory: URL,
        dataDirectory: URL
    ) -> (data: Data, exitCode: Int32) {
        inProcessLock.lock()
        defer { inProcessLock.unlock() }

        let fm = FileManager.default
        let downloads = downloadsDirectory.standardizedFileURL
        let dataDir = dataDirectory.standardizedFileURL
        let historyFile = dataDir.appendingPathComponent("sort_history.jsonl")

        do {
            try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        } catch {
            return textResult("Не удалось подготовить папку данных: \(error.localizedDescription)", code: 1)
        }

        // Advisory cross-process lock placed in temp dir so DownloadsStorageBootstrap
        // never sees an unexpected file inside the protected DownloadsAutomation folder.
        let lockHash = SHA256.hash(data: Data(dataDir.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let lockPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.silowell.engine-\(lockHash).lock").path
        let lockFD = open(lockPath, O_CREAT | O_RDWR, 0o600)
        if lockFD >= 0 {
            _ = flock(lockFD, LOCK_EX)
        }
        defer {
            if lockFD >= 0 {
                _ = flock(lockFD, LOCK_UN)
                close(lockFD)
            }
        }

        guard let command = arguments.first else {
            return previewAll(downloads: downloads)
        }

        switch command {
        case "--existing-preview":
            return existingPreview(downloads: downloads)

        case "--existing-file":
            guard arguments.count >= 2 else {
                return jsonOutcome("error", message: "Отсутствуют данные файла.", code: 1)
            }
            return existingSort(tokenJSON: arguments[1], downloads: downloads, historyFile: historyFile)

        case "--file":
            guard arguments.count >= 2 else {
                return textResult("Не указано имя файла.", code: 1)
            }
            let expectedID: String? = {
                if let idx = arguments.firstIndex(of: "--expected-file-id"), idx + 1 < arguments.count {
                    return arguments[idx + 1]
                }
                return nil
            }()
            return sortSingleFile(
                name: arguments[1],
                expectedFileID: expectedID,
                downloads: downloads,
                historyFile: historyFile
            )

        case "--apply":
            return applyAll(downloads: downloads, historyFile: historyFile)

        case "--preview":
            return previewAll(downloads: downloads)

        case "--history", "--recover-history":
            return historyJSON(downloads: downloads, historyFile: historyFile)

        case "--clear-history":
            return clearHistory(historyFile: historyFile)

        case "--undo":
            let opID = arguments.count >= 2 ? arguments[1] : "latest"
            return undoOperation(id: opID, downloads: downloads, historyFile: historyFile)

        case "--independent-toggle":
            guard arguments.count >= 3 else {
                return textResult("Неверные параметры переключения.", code: 1)
            }
            return independentToggle(id: arguments[1], axis: arguments[2], downloads: downloads, historyFile: historyFile)

        case "--independent-rename":
            guard arguments.count >= 3 else {
                return textResult("Неверные параметры переименования.", code: 1)
            }
            return independentRename(id: arguments[1], newName: arguments[2], downloads: downloads, historyFile: historyFile)

        case "--pending":
            return textResult("Нет отложенных файлов.", code: 0)

        default:
            return textResult("Неизвестная команда: \(command)", code: 1)
        }
    }

    // MARK: - Classification & Naming

    static func category(for filename: String) -> String {
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        guard !ext.isEmpty else { return "Остальное" }
        for (category, extensions) in categoryExtensions where extensions.contains(ext) {
            return category
        }
        return "Остальное"
    }

    static func proposedFileName(for fileURL: URL, category: String) -> String {
        let original = fileURL.lastPathComponent
        let ext = fileURL.pathExtension
        let extLower = ext.lowercased()
        if extLower == "app" {
            return original
        }
        if category == "Изображения" && dateImageExtensions.contains(extLower) {
            if let date = imageCaptureDate(for: fileURL) {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = "yyyy-MM-dd_HH-mm"
                let base = df.string(from: date)
                if !original.hasPrefix(base) {
                    return ext.isEmpty ? base : "\(base).\(extLower)"
                }
            }
        }
        return original
    }

    private static func imageCaptureDate(for url: URL) -> Date? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
               let raw = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = "yyyy:MM:dd HH:mm:ss"
                if let parsed = df.date(from: raw) { return parsed }
            }
            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
               let raw = tiff[kCGImagePropertyTIFFDateTime] as? String {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = "yyyy:MM:dd HH:mm:ss"
                if let parsed = df.date(from: raw) { return parsed }
            }
        }
        return nil
    }

    /// Case-insensitive collision-safe target URL inside a directory.
    /// Prevents `IMG_2769.HEIC` and `IMG_2770.heic` taken in the same minute from colliding on APFS.
    static func uniqueDestinationURL(in directory: URL, preferredName: String) -> URL {
        let fm = FileManager.default
        let existingLower = Set(
            ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? [])
                .map { $0.lowercased() }
        )
        if !existingLower.contains(preferredName.lowercased()) {
            return directory.appendingPathComponent(preferredName)
        }
        let url = URL(fileURLWithPath: preferredName)
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var index = 2
        while index < 10_000 {
            let candidate = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            if !existingLower.contains(candidate.lowercased()) {
                return directory.appendingPathComponent(candidate)
            }
            index += 1
        }
        return directory.appendingPathComponent("\(UUID().uuidString)-\(preferredName)")
    }

    private static func hasCaseInsensitiveEntry(named name: String, in directory: URL, excluding: String? = nil) -> Bool {
        let lower = name.lowercased()
        let excludeLower = excluding?.lowercased()
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return entries.contains { entry in
            let el = entry.lowercased()
            return el == lower && el != excludeLower
        }
    }

    // MARK: - Scanning

    private static func isSafeFilename(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.hasPrefix(".")
            && !name.contains("/")
            && !name.contains("\\")
    }

    private static func eligibleRootFiles(in downloads: URL) -> [URL] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: downloads,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls.filter { url in
            let name = url.lastPathComponent
            guard isSafeFilename(name), !managedCategorySet.contains(name) else { return false }
            let extLower = url.pathExtension.lowercased()
            guard !temporaryExtensions.contains(extLower) else { return false }
            var st = stat()
            guard lstat(url.path, &st) == 0 else { return false }
            let kind = st.st_mode & mode_t(S_IFMT)
            if extLower == "app" {
                return kind == mode_t(S_IFDIR)
            }
            return kind == mode_t(S_IFREG)
        }.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static func fileMetadata(at url: URL) -> (fileID: String, size: Int64, mtimeNS: Int64, kind: String)? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        let mode = st.st_mode & mode_t(S_IFMT)
        let isApp = url.pathExtension.caseInsensitiveCompare("app") == .orderedSame && mode == mode_t(S_IFDIR)
        guard isApp || mode == mode_t(S_IFREG) else { return nil }
        let fileID = "\(st.st_dev):\(st.st_ino)"
        let mtimeNS = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        let size: Int64
        if isApp {
            size = (try? AppBundleInspector.snapshot(at: url).byteCount) ?? Int64(st.st_size)
        } else {
            size = Int64(st.st_size)
        }
        return (fileID, size, mtimeNS, isApp ? "app_bundle" : "file")
    }

    private static func sha256Hex(of url: URL, isApp: Bool, maxBytes: Int64? = nil) -> String {
        if isApp {
            let identifier = (try? AppBundleInspector.snapshot(at: url).identifier) ?? url.lastPathComponent
            let digest = SHA256.hash(data: Data(identifier.utf8))
            return digest.map { String(format: "%02x", $0) }.joined()
        }
        if let maxBytes, let meta = fileMetadata(at: url), meta.size > maxBytes {
            // Avoid saturating CPU/SSD hashing multi-gigabyte images (e.g., macOS IPSWs) during UI preview.
            let fingerprint = "\(meta.fileID):\(meta.size):\(meta.mtimeNS)"
            let digest = SHA256.hash(data: Data(fingerprint.utf8))
            return digest.map { String(format: "%02x", $0) }.joined()
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = (try? handle.read(upToCount: 1_048_576)) ?? nil
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Commands

    private static func existingPreview(downloads: URL) -> (data: Data, exitCode: Int32) {
        let files = eligibleRootFiles(in: downloads).compactMap { url -> [String: Any]? in
            guard let meta = fileMetadata(at: url) else { return nil }
            let cat = category(for: url.lastPathComponent)
            let targetName = proposedFileName(for: url, category: cat)
            let catDir = downloads.appendingPathComponent(cat, isDirectory: true)
            let conflict = hasCaseInsensitiveEntry(named: targetName, in: catDir)
            let sha = sha256Hex(of: url, isApp: meta.kind == "app_bundle", maxBytes: maxPreviewHashBytes)
            return [
                "name": url.lastPathComponent,
                "file_id": meta.fileID,
                "sha256": sha,
                "size": meta.size,
                "mtime_ns": meta.mtimeNS,
                "category": cat,
                "target_name": targetName,
                "conflict": conflict,
                "file_kind": meta.kind,
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: ["files": files]) else {
            return textResult("{\"files\":[]}", code: 0)
        }
        return (data, 0)
    }

    private static func existingSort(tokenJSON: String, downloads: URL, historyFile: URL) -> (data: Data, exitCode: Int32) {
        guard let tokenData = tokenJSON.data(using: .utf8),
              let snapshot = try? JSONDecoder().decode(ExistingDownload.self, from: tokenData) else {
            return jsonOutcome("error", message: "Некорректные данные файла.", code: 1)
        }

        // Check if this exact file_id was already sorted (e.g., watcher won the race)
        let ops = foldedOperations(downloads: downloads, historyFile: historyFile)
        if let existing = ops.first(where: {
            ($0["file_id"] as? String) == snapshot.file_id && ($0["is_categorized"] as? Bool) == true
        }) {
            let name = (existing["current_name"] as? String) ?? snapshot.name
            let cat = (existing["category"] as? String) ?? snapshot.category
            return jsonOutcome("already_sorted", message: "Уже отсортирован: \(cat)/\(name)", code: 0)
        }

        // Verify the file content has not changed since the user granted consent
        let sourceURL = downloads.appendingPathComponent(snapshot.name)
        guard let meta = fileMetadata(at: sourceURL) else {
            return jsonOutcome("error", message: "Файл больше не найден: \(snapshot.name)", code: 1)
        }
        guard meta.fileID == snapshot.file_id, meta.size == snapshot.size else {
            return jsonOutcome("error", message: "Файл изменился после проверки: \(snapshot.name)", code: 1)
        }
        let currentHash = sha256Hex(of: sourceURL, isApp: meta.kind == "app_bundle", maxBytes: maxPreviewHashBytes)
        if !snapshot.sha256.isEmpty && currentHash != snapshot.sha256 {
            return jsonOutcome("error", message: "Содержимое файла изменилось: \(snapshot.name)", code: 1)
        }

        let result = moveFileIntoCategory(
            filename: snapshot.name,
            expectedFileID: snapshot.file_id,
            downloads: downloads,
            historyFile: historyFile
        )
        switch result {
        case let .success(message):
            return jsonOutcome("moved", message: message, code: 0)
        case let .failure(err):
            return jsonOutcome("error", message: err.localizedDescription, code: 1)
        }
    }

    private static func sortSingleFile(
        name: String,
        expectedFileID: String?,
        downloads: URL,
        historyFile: URL
    ) -> (data: Data, exitCode: Int32) {
        switch moveFileIntoCategory(
            filename: name,
            expectedFileID: expectedFileID,
            downloads: downloads,
            historyFile: historyFile
        ) {
        case let .success(message):
            return textResult(message, code: 0)
        case let .failure(err):
            return textResult(err.localizedDescription, code: 1)
        }
    }

    private static func previewAll(downloads: URL) -> (data: Data, exitCode: Int32) {
        let files = eligibleRootFiles(in: downloads)
        if files.isEmpty {
            return textResult("В папке «Загрузки» нет файлов для сортировки.", code: 0)
        }
        let lines = files.map { url -> String in
            let cat = category(for: url.lastPathComponent)
            let target = proposedFileName(for: url, category: cat)
            return "\(url.lastPathComponent) → \(cat)/\(target)"
        }
        return textResult(lines.joined(separator: "\n"), code: 0)
    }

    private static func applyAll(downloads: URL, historyFile: URL) -> (data: Data, exitCode: Int32) {
        let files = eligibleRootFiles(in: downloads)
        if files.isEmpty {
            return textResult("В папке «Загрузки» нет файлов для сортировки.", code: 0)
        }
        var moved = 0
        var errors: [String] = []
        for url in files {
            switch moveFileIntoCategory(
                filename: url.lastPathComponent,
                expectedFileID: nil,
                downloads: downloads,
                historyFile: historyFile
            ) {
            case .success:
                moved += 1
            case let .failure(err):
                errors.append("\(url.lastPathComponent): \(err.localizedDescription)")
            }
        }
        var summary = "Отсортировано файлов: \(moved)"
        if !errors.isEmpty {
            summary += "\nОшибки:\n" + errors.joined(separator: "\n")
        }
        return textResult(summary, code: errors.isEmpty ? 0 : 1)
    }

    private static func moveFileIntoCategory(
        filename: String,
        expectedFileID: String?,
        downloads: URL,
        historyFile: URL
    ) -> Result<String, NSError> {
        guard isSafeFilename(filename) else {
            return .failure(makeError("Небезопасное имя файла: \(filename)"))
        }
        let fm = FileManager.default
        let sourceURL = downloads.appendingPathComponent(filename)
        guard let meta = fileMetadata(at: sourceURL) else {
            return .failure(makeError("Файл не найден или недоступен: \(filename)"))
        }
        if let expectedFileID, !expectedFileID.isEmpty, expectedFileID != meta.fileID {
            return .failure(makeError("Файл изменился до сортировки: \(filename)"))
        }

        let cat = category(for: filename)
        let targetDir = downloads.appendingPathComponent(cat, isDirectory: true)
        do {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        } catch {
            return .failure(makeError("Не удалось создать папку «\(cat)»: \(error.localizedDescription)"))
        }

        let preferredName = proposedFileName(for: sourceURL, category: cat)
        let destinationURL = uniqueDestinationURL(in: targetDir, preferredName: preferredName)
        let finalName = destinationURL.lastPathComponent
        let opID = UUID().uuidString.lowercased()
        let timestamp = isoNow()
        let sha = sha256Hex(of: sourceURL, isApp: meta.kind == "app_bundle")

        appendHistoryEvent([
            "id": opID,
            "old_name": filename,
            "new_name": finalName,
            "category": cat,
            "timestamp": timestamp,
            "event": "planned",
            "undoable": false,
            "independent_version": 3,
            "file_id": meta.fileID,
            "sha256": sha,
            "size": meta.size,
            "file_kind": meta.kind,
        ], to: historyFile)

        do {
            try fm.moveItem(at: sourceURL, to: destinationURL)
        } catch {
            appendHistoryEvent([
                "id": opID,
                "event": "failed",
                "undoable": false,
                "timestamp": isoNow(),
            ], to: historyFile)
            return .failure(makeError("Не удалось переместить файл: \(error.localizedDescription)"))
        }

        let event: [String: Any] = [
            "id": opID,
            "old_name": filename,
            "new_name": finalName,
            "category": cat,
            "timestamp": timestamp,
            "event": "applied",
            "undoable": true,
            "independent_version": 3,
            "file_id": meta.fileID,
            "sha256": sha,
            "size": meta.size,
            "current_name": finalName,
            "manual_name": "",
            "needs_manual_name": (filename == finalName),
            "current_location": cat,
            "current_path": destinationURL.path,
            "name_is_renamed": (filename != finalName),
            "is_categorized": true,
            "file_kind": meta.kind,
        ]
        appendHistoryEvent(event, to: historyFile)
        return .success("\(filename) → \(cat)/\(finalName)")
    }

    // MARK: - History, Clear, Undo & Independent Toggles

    private static func readHistoryEvents(from historyFile: URL) -> [[String: Any]] {
        guard let raw = try? String(contentsOf: historyFile, encoding: .utf8) else { return [] }
        return raw
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> [String: Any]? in
                guard let data = String(line).data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return nil
                }
                return obj
            }
    }

    private static func appendHistoryEvent(_ event: [String: Any], to historyFile: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: event),
              var line = String(data: data, encoding: .utf8) else { return }
        line.append("\n")
        guard let lineData = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: historyFile.path) {
            fm.createFile(atPath: historyFile.path, contents: lineData)
            return
        }
        if let handle = try? FileHandle(forWritingTo: historyFile) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: lineData)
        }
    }

    private static func foldedOperations(downloads: URL, historyFile: URL) -> [[String: Any]] {
        let events = readHistoryEvents(from: historyFile)
        var clearedCutoff: Date?
        var byID: [String: [String: Any]] = [:]
        var order: [String] = []

        for ev in events {
            if let type = ev["event"] as? String, type == "history_cleared" {
                if let ts = ev["timestamp"] as? String,
                   let d = isoFractional.date(from: ts) ?? isoWhole.date(from: ts) {
                    clearedCutoff = d
                }
                byID.removeAll()
                order.removeAll()
                continue
            }
            guard let id = ev["id"] as? String, !id.isEmpty else { continue }
            if let clearedCutoff,
               let ts = ev["timestamp"] as? String,
               let d = isoFractional.date(from: ts) ?? isoWhole.date(from: ts),
               d <= clearedCutoff {
                continue
            }
            if byID[id] == nil {
                order.append(id)
                byID[id] = ev
            } else {
                var merged = byID[id] ?? [:]
                for (k, v) in ev { merged[k] = v }
                byID[id] = merged
            }
        }

        // Enrich live existence & action availability for every visible entry
        return order.reversed().compactMap { id in
            guard var op = byID[id] else { return nil }
            let category = (op["category"] as? String) ?? "Остальное"
            let oldName = (op["old_name"] as? String) ?? ""
            let newName = (op["new_name"] as? String) ?? oldName
            let currentName = (op["current_name"] as? String) ?? newName
            let manualName = (op["manual_name"] as? String) ?? ""
            let eventName = (op["event"] as? String) ?? "applied"
            let isCategorized = (op["is_categorized"] as? Bool) ?? (op["current_location"] as? String != "Downloads")
            let currentDir = isCategorized ? downloads.appendingPathComponent(category, isDirectory: true) : downloads
            let liveURL = currentDir.appendingPathComponent(currentName)
            let exists = FileManager.default.fileExists(atPath: liveURL.path)

            op["old_name"] = oldName
            op["new_name"] = newName
            op["category"] = category
            op["timestamp"] = (op["timestamp"] as? String) ?? ""
            op["event"] = eventName
            op["undoable"] = (op["undoable"] as? Bool) ?? (eventName == "applied" || eventName == "independent_committed")
            op["current_name"] = currentName
            op["manual_name"] = manualName
            op["current_location"] = isCategorized ? category : "Downloads"
            op["current_path"] = liveURL.path
            op["file_exists"] = exists
            op["is_categorized"] = isCategorized
            let targetRenamedName = manualName.isEmpty ? newName : manualName
            let nameIsRenamed = (op["name_is_renamed"] as? Bool) ?? (currentName != oldName)
            op["name_is_renamed"] = nameIsRenamed
            op["needs_manual_name"] = (oldName == newName && manualName.isEmpty)

            if !exists {
                op["name_action_available"] = false
                op["name_reason"] = "Файл больше не найден"
                op["location_action_available"] = false
                op["location_reason"] = "Файл больше не найден"
            } else if op["file_kind"] as? String == "app_bundle" {
                op["name_action_available"] = false
                op["name_reason"] = "Переименование недоступно для этого типа"
                op["location_action_available"] = true
                op["location_reason"] = ""
            } else {
                op["name_action_available"] = true
                op["name_reason"] = (oldName == targetRenamedName && manualName.isEmpty) ? "Задайте новое имя вручную" : ""
                op["location_action_available"] = (category != "Downloads")
                op["location_reason"] = ""
            }
            return op
        }
    }

    private static func historyJSON(downloads: URL, historyFile: URL) -> (data: Data, exitCode: Int32) {
        let ops = foldedOperations(downloads: downloads, historyFile: historyFile)
        guard let data = try? JSONSerialization.data(withJSONObject: ["operations": ops]) else {
            return textResult("{\"operations\":[]}", code: 0)
        }
        return (data, 0)
    }

    private static func clearHistory(historyFile: URL) -> (data: Data, exitCode: Int32) {
        appendHistoryEvent([
            "id": UUID().uuidString.lowercased(),
            "event": "history_cleared",
            "timestamp": isoNow(),
        ], to: historyFile)
        return textResult("История очищена.", code: 0)
    }

    private static func undoOperation(id: String, downloads: URL, historyFile: URL) -> (data: Data, exitCode: Int32) {
        let ops = foldedOperations(downloads: downloads, historyFile: historyFile)
        guard let op = (id == "latest" ? ops.first : ops.first(where: { ($0["id"] as? String) == id })),
              let opID = op["id"] as? String else {
            return textResult("Операция не найдена.", code: 1)
        }
        let category = (op["category"] as? String) ?? "Остальное"
        let oldName = (op["old_name"] as? String) ?? ""
        let currentName = (op["current_name"] as? String) ?? oldName
        let isCategorized = (op["is_categorized"] as? Bool) ?? true
        let sourceDir = isCategorized ? downloads.appendingPathComponent(category, isDirectory: true) : downloads
        let sourceURL = sourceDir.appendingPathComponent(currentName)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            return textResult("Файл больше не найден: \(currentName)", code: 1)
        }
        let targetURL = uniqueDestinationURL(in: downloads, preferredName: oldName.isEmpty ? currentName : oldName)
        do {
            try FileManager.default.moveItem(at: sourceURL, to: targetURL)
        } catch {
            return textResult("Не удалось вернуть файл: \(error.localizedDescription)", code: 1)
        }
        appendHistoryEvent([
            "id": opID,
            "event": "undone",
            "undoable": false,
            "current_name": targetURL.lastPathComponent,
            "current_location": "Downloads",
            "current_path": targetURL.path,
            "is_categorized": false,
            "name_is_renamed": false,
            "timestamp": isoNow(),
        ], to: historyFile)
        return textResult("Возвращено в Загрузки: \(targetURL.lastPathComponent)", code: 0)
    }

    private static func independentToggle(
        id: String,
        axis: String,
        downloads: URL,
        historyFile: URL
    ) -> (data: Data, exitCode: Int32) {
        let ops = foldedOperations(downloads: downloads, historyFile: historyFile)
        guard let op = ops.first(where: { ($0["id"] as? String) == id }) else {
            return textResult("Операция не найдена.", code: 1)
        }
        let category = (op["category"] as? String) ?? "Остальное"
        let oldName = (op["old_name"] as? String) ?? ""
        let newName = (op["new_name"] as? String) ?? oldName
        let manualName = (op["manual_name"] as? String) ?? ""
        let currentName = (op["current_name"] as? String) ?? newName
        let isCategorized = (op["is_categorized"] as? Bool) ?? true
        let nameIsRenamed = (op["name_is_renamed"] as? Bool) ?? (currentName != oldName)

        let sourceDir = isCategorized ? downloads.appendingPathComponent(category, isDirectory: true) : downloads
        let sourceURL = sourceDir.appendingPathComponent(currentName)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            return textResult("Файл больше не найден: \(currentName)", code: 1)
        }

        if axis == "location" {
            let nextCategorized = !isCategorized
            let targetDir = nextCategorized ? downloads.appendingPathComponent(category, isDirectory: true) : downloads
            try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
            let destURL = uniqueDestinationURL(in: targetDir, preferredName: currentName)
            do {
                try FileManager.default.moveItem(at: sourceURL, to: destURL)
            } catch {
                return textResult("Не удалось переместить файл: \(error.localizedDescription)", code: 1)
            }
            appendHistoryEvent([
                "id": id,
                "event": "independent_committed",
                "current_name": destURL.lastPathComponent,
                "current_location": nextCategorized ? category : "Downloads",
                "current_path": destURL.path,
                "is_categorized": nextCategorized,
                "timestamp": isoNow(),
            ], to: historyFile)
            return textResult(nextCategorized ? "Перемещено в \(category)" : "Возвращено в Загрузки", code: 0)
        } else if axis == "name" {
            let targetName = nameIsRenamed ? oldName : (manualName.isEmpty ? newName : manualName)
            guard !targetName.isEmpty, isSafeFilename(targetName) else {
                return textResult("Недопустимое имя файла.", code: 1)
            }
            if targetName == currentName {
                return textResult("Имя не изменилось.", code: 0)
            }
            let destURL = uniqueDestinationURL(in: sourceDir, preferredName: targetName)
            do {
                try FileManager.default.moveItem(at: sourceURL, to: destURL)
            } catch {
                return textResult("Не удалось переименовать файл: \(error.localizedDescription)", code: 1)
            }
            appendHistoryEvent([
                "id": id,
                "event": "independent_committed",
                "current_name": destURL.lastPathComponent,
                "current_path": destURL.path,
                "name_is_renamed": !nameIsRenamed,
                "timestamp": isoNow(),
            ], to: historyFile)
            return textResult("Переименовано в \(destURL.lastPathComponent)", code: 0)
        }
        return textResult("Неизвестная ось действия: \(axis)", code: 1)
    }

    private static func independentRename(
        id: String,
        newName: String,
        downloads: URL,
        historyFile: URL
    ) -> (data: Data, exitCode: Int32) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeFilename(trimmed) else {
            return textResult("Недопустимое имя файла.", code: 1)
        }
        let ops = foldedOperations(downloads: downloads, historyFile: historyFile)
        guard let op = ops.first(where: { ($0["id"] as? String) == id }) else {
            return textResult("Операция не найдена.", code: 1)
        }
        let category = (op["category"] as? String) ?? "Остальное"
        let currentName = (op["current_name"] as? String) ?? ""
        let isCategorized = (op["is_categorized"] as? Bool) ?? true
        let dir = isCategorized ? downloads.appendingPathComponent(category, isDirectory: true) : downloads
        let sourceURL = dir.appendingPathComponent(currentName)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            return textResult("Файл больше не найден.", code: 1)
        }
        if trimmed == currentName {
            return textResult("Имя не изменилось.", code: 0)
        }
        let destURL = uniqueDestinationURL(in: dir, preferredName: trimmed)
        do {
            try FileManager.default.moveItem(at: sourceURL, to: destURL)
        } catch {
            return textResult("Не удалось переименовать файл: \(error.localizedDescription)", code: 1)
        }
        appendHistoryEvent([
            "id": id,
            "event": "independent_committed",
            "current_name": destURL.lastPathComponent,
            "manual_name": destURL.lastPathComponent,
            "needs_manual_name": false,
            "current_path": destURL.path,
            "name_is_renamed": true,
            "timestamp": isoNow(),
        ], to: historyFile)
        return textResult("Переименовано в \(destURL.lastPathComponent)", code: 0)
    }

    // MARK: - Helpers

    private static func isoNow() -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt.string(from: Date())
    }

    private static func makeError(_ message: String) -> NSError {
        NSError(domain: "SiloWell.NativeSortEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func textResult(_ text: String, code: Int32) -> (data: Data, exitCode: Int32) {
        (Data(text.utf8), code)
    }

    private static func jsonOutcome(_ outcome: String, message: String, code: Int32) -> (data: Data, exitCode: Int32) {
        let payload: [String: String] = ["outcome": outcome, "message": message]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        return (data, code)
    }
}
