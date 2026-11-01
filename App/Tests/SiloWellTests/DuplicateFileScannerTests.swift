import Foundation
import XCTest
@testable import SiloWellApp

final class DuplicateFileScannerTests: XCTestCase {
    func testLoadsCanonicalManagedCategoryNamesFromSwiftPMResource() {
        XCTAssertEqual(DuplicateFileScanner.managedCategoryNames, Set([
            "Документы", "Изображения", "Видео", "Аудио", "Архивы",
            "Программы", "Торренты", "Код", "Остальное"
        ]))
    }

    func testScansEveryCanonicalManagedCategory() throws {
        let downloads = try makeDownloadsDirectory()
        let bytes = Data("same sandbox fixture in every managed category".utf8)
        let rootCopy = downloads.appendingPathComponent("root-copy.txt")
        try bytes.write(to: rootCopy)
        var expectedFiles: Set<URL> = [rootCopy]

        for name in DuplicateFileScanner.managedCategoryNames {
            let directory = downloads.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let copy = directory.appendingPathComponent("copy.txt")
            try bytes.write(to: copy)
            expectedFiles.insert(copy)
        }

        let result = DuplicateFileScanner.scan(in: downloads)

        XCTAssertEqual(result.examinedFileCount, 10)
        XCTAssertEqual(result.unreadableFileCount, 0)
        XCTAssertEqual(result.groups.count, 1)
        XCTAssertEqual(Set(result.groups[0].files), expectedFiles)
    }

    private func makeDownloadsDirectory() throws -> URL {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "duplicate-scan")
        let downloads = fixture.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        return downloads
    }

    func testFindsDuplicatesBetweenRootAndCategoriesAndAcrossCategoriesWithoutChangingFiles() throws {
        let downloads = try makeDownloadsDirectory()
        let documents = downloads.appendingPathComponent("Документы", isDirectory: true)
        let images = downloads.appendingPathComponent("Изображения", isDirectory: true)
        let video = downloads.appendingPathComponent("Видео", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: video, withIntermediateDirectories: false)

        let rootDocument = downloads.appendingPathComponent("root-copy.txt")
        let categoryDocument = documents.appendingPathComponent("category-copy.txt")
        let image = images.appendingPathComponent("image-copy.png")
        let videoFile = video.appendingPathComponent("video-copy.mp4")
        let unique = downloads.appendingPathComponent("unique.txt")
        try Data("root and category match".utf8).write(to: rootDocument)
        try Data("root and category match".utf8).write(to: categoryDocument)
        try Data("two categories match".utf8).write(to: image)
        try Data("two categories match".utf8).write(to: videoFile)
        try Data("unique bytes".utf8).write(to: unique)
        let files = [rootDocument, categoryDocument, image, videoFile, unique]
        let before = try files.map { try Data(contentsOf: $0) }

        let result = DuplicateFileScanner.scan(in: downloads)

        XCTAssertEqual(result.groups.count, 2)
        XCTAssertEqual(Set(result.groups.map { Set($0.files) }), Set([
            Set([rootDocument, categoryDocument]),
            Set([image, videoFile])
        ]))
        XCTAssertEqual(result.examinedFileCount, 5)
        XCTAssertEqual(result.unreadableFileCount, 0)
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: downloads.path).count, 5)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: documents.path), ["category-copy.txt"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: images.path), ["image-copy.png"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: video.path), ["video-copy.mp4"])
    }

    func testSkipsUnmanagedFoldersNestedFilesAndSymbolicLinks() throws {
        let downloads = try makeDownloadsDirectory()
        let managed = downloads.appendingPathComponent("Документы", isDirectory: true)
        let nested = managed.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let rootFile = downloads.appendingPathComponent("root.txt")
        let nestedFile = nested.appendingPathComponent("nested.txt")
        let sharedBytes = Data("must not be read through excluded paths".utf8)
        try sharedBytes.write(to: rootFile)
        try sharedBytes.write(to: nestedFile)

        for name in ["Mac-Backup", "MacBackup", "Smart Downloads", "VidBee"] {
            let folder = downloads.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try sharedBytes.write(to: folder.appendingPathComponent("duplicate.txt"))
        }

        let fileLink = managed.appendingPathComponent("linked-root.txt")
        try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: rootFile)
        let linkedCategory = downloads.appendingPathComponent("Изображения", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedCategory, withDestinationURL: nested)

        let result = DuplicateFileScanner.scan(in: downloads)

        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertEqual(result.examinedFileCount, 1)
        XCTAssertEqual(result.unreadableFileCount, 0)
        XCTAssertEqual(try Data(contentsOf: rootFile), sharedBytes)
        XCTAssertEqual(try Data(contentsOf: nestedFile), sharedBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileLink.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: linkedCategory.path))
        for name in ["Mac-Backup", "MacBackup", "Smart Downloads", "VidBee"] {
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: downloads.appendingPathComponent(name, isDirectory: true).path
            ))
        }
    }

    func testExistingExplicitScannerIgnoresFoldersAndSymbolicLinks() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "duplicate-explicit")
        let target = directory.appendingPathComponent("target.txt")
        let link = directory.appendingPathComponent("link.txt")
        let folder = directory.appendingPathComponent("folder", isDirectory: true)
        try Data("content".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

        let result = DuplicateFileScanner.scan([target, link, folder])

        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertEqual(result.examinedFileCount, 1)
        XCTAssertEqual(result.unreadableFileCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(try Data(contentsOf: target), Data("content".utf8))
    }

    func testDoesNotTraverseCategoryReplacedBySymbolicLinkAfterValidation() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "duplicate-category-race")
        let downloads = fixture.appendingPathComponent("Downloads", isDirectory: true)
        let category = downloads.appendingPathComponent("Документы", isDirectory: true)
        let outsideRoot = fixture.appendingPathComponent("outside-allowed-root", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: category, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: false)
        try Data("inside original category".utf8).write(to: category.appendingPathComponent("original.txt"))
        let outsideFile = outsideRoot.appendingPathComponent("must-not-be-read.txt")
        try Data("outside the allowed scan root".utf8).write(to: outsideFile)

        var substitutionOccurred = false
        let result = DuplicateFileScanner.scan(in: downloads) { checkedCategory in
            guard checkedCategory == category, !substitutionOccurred else { return }
            substitutionOccurred = true
            try? FileManager.default.removeItem(at: category)
            try? FileManager.default.createSymbolicLink(at: category, withDestinationURL: outsideRoot)
        }

        XCTAssertTrue(substitutionOccurred, "The test must replace the checked directory before openat.")
        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertEqual(result.examinedFileCount, 0)
        XCTAssertEqual(result.unreadableFileCount, 1)
        XCTAssertEqual(try Data(contentsOf: outsideFile), Data("outside the allowed scan root".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: category.path))
        var categoryInfo = stat()
        XCTAssertEqual(lstat(category.path, &categoryInfo), 0)
        XCTAssertEqual(categoryInfo.st_mode & mode_t(S_IFMT), mode_t(S_IFLNK))
    }

    func testRejectsDownloadsRootThatIsASymbolicLinkOutsideAllowedRoot() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "duplicate-root-boundary")
        let outsideRoot = fixture.appendingPathComponent("outside-root", isDirectory: true)
        let downloadsLink = fixture.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: false)
        try Data("outside".utf8).write(to: outsideRoot.appendingPathComponent("one.txt"))
        try Data("outside".utf8).write(to: outsideRoot.appendingPathComponent("two.txt"))
        try FileManager.default.createSymbolicLink(at: downloadsLink, withDestinationURL: outsideRoot)

        let result = DuplicateFileScanner.scan(in: downloadsLink)

        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertEqual(result.examinedFileCount, 0)
        XCTAssertEqual(result.unreadableFileCount, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outsideRoot.path).sorted(), ["one.txt", "two.txt"])
    }
}
