import Foundation

struct FileReadiness {
    enum Status: Equatable {
        case observing
        case stabilizing
        case readyCandidate
        case unavailable
    }

    private struct Snapshot: Equatable {
        let size: Int64
        let modificationDate: Date
        let identifier: String
        let digest: String
    }

    private struct Observation {
        var snapshot: Snapshot
        var firstSeen: Date
        var stableChecks: Int
    }

    private var observations: [URL: Observation] = [:]

    private let temporaryExtensions: Set<String> = [
        "download", "crdownload", "part", "tmp"
    ]

    mutating func check(
        _ url: URL,
        at now: Date = Date()
    ) -> Status {
        let url = url.standardizedFileURL

        guard url.isFileURL,
              !url.hasDirectoryPath,
              !url.lastPathComponent.hasPrefix("."),
              !temporaryExtensions.contains(
                  url.pathExtension.lowercased()
              )
        else {
            observations.removeValue(forKey: url)
            return .unavailable
        }

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .fileResourceIdentifierKey
        ]

        guard let values = try? url.resourceValues(forKeys: keys),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let size = values.fileSize,
              let modified = values.contentModificationDate,
              let identifier = values.fileResourceIdentifier
        else {
            observations.removeValue(forKey: url)
            return .unavailable
        }

        guard size >= 0 else {
            observations.removeValue(forKey: url)
            return .unavailable
        }

        // Если метаданные изменились, файл ещё не стабилен.
        // Полное чтение содержимого сейчас не требуется.
        if let previous = observations[url],
           (
               previous.snapshot.size != Int64(size)
               || previous.snapshot.modificationDate != modified
               || previous.snapshot.identifier != String(describing: identifier)
           ) {
            observations[url] = Observation(
                snapshot: Snapshot(
                    size: Int64(size),
                    modificationDate: modified,
                    identifier: String(describing: identifier),
                    digest: ""
                ),
                firstSeen: now,
                stableChecks: 0
            )
            return .stabilizing
        }

        guard let digest = try? FileHasher.sha256(at: url) else {
            observations.removeValue(forKey: url)
            return .stabilizing
        }

        let snapshot = Snapshot(
            size: Int64(size),
            modificationDate: modified,
            identifier: String(describing: identifier),
            digest: digest
        )

        guard var previous = observations[url] else {
            observations[url] = Observation(
                snapshot: snapshot,
                firstSeen: now,
                stableChecks: 0
            )
            return .observing
        }

        if previous.snapshot != snapshot {
            observations[url] = Observation(
                snapshot: snapshot,
                firstSeen: now,
                stableChecks: 0
            )
            return .stabilizing
        }

        previous.stableChecks += 1
        observations[url] = previous

        let elapsed = now.timeIntervalSince(previous.firstSeen)

        if elapsed >= 5 && previous.stableChecks >= 2 {
            return .readyCandidate
        }

        return .stabilizing
    }

    mutating func forget(_ url: URL) {
        observations.removeValue(
            forKey: url.standardizedFileURL
        )
    }
}
