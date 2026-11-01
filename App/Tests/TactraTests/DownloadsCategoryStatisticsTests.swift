import Foundation
import XCTest
@testable import SiloWellApp

final class DownloadsCategoryStatisticsTests: XCTestCase {
    func testCountsDirectRegularFilesAndSumsMetadataSizesOnly() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "category-statistics")
        let category = DownloadsCategory(name: "Documents")
        let directory = root.appendingPathComponent(category.name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)

        try Data(repeating: 1, count: 7).write(to: directory.appendingPathComponent("one.pdf"))
        try Data(repeating: 2, count: 13).write(to: directory.appendingPathComponent("two.txt"))
        let nested = directory.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data(repeating: 3, count: 101).write(to: nested.appendingPathComponent("ignored.bin"))

        let statistics = DownloadsCategoryStatistics.statistics(root: root, category: category)
        XCTAssertEqual(statistics.fileCount, 2)
        XCTAssertEqual(statistics.totalBytes, 20)
        XCTAssertEqual(statistics.summary, "2 файла · 20 Б")
        XCTAssertEqual(
            DownloadsCategoryStatistics.existingDirectory(root: root, category: category)?.standardizedFileURL,
            directory.standardizedFileURL
        )
    }

    func testMissingCategoryReportsZeroAndDoesNotCreateDirectory() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "category-statistics-missing")
        let category = DownloadsCategory(name: "Documents")

        let statistics = DownloadsCategoryStatistics.statistics(root: root, category: category)
        XCTAssertEqual(statistics.fileCount, 0)
        XCTAssertEqual(statistics.totalBytes, 0)
        XCTAssertEqual(statistics.summary, "0 файлов · 0 Б")
        XCTAssertNil(DownloadsCategoryStatistics.existingDirectory(root: root, category: category))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(category.name).path))
    }

    func testSymbolicLinkFilesAndCategoryDirectoriesAreNotFollowed() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "category-statistics-symlink")
        let outsideTarget = root.appendingPathComponent("target.txt")
        try Data(repeating: 1, count: 37).write(to: outsideTarget)

        let documents = DownloadsCategory(name: "Documents")
        let documentsDirectory = root.appendingPathComponent(documents.name, isDirectory: true)
        try FileManager.default.createDirectory(at: documentsDirectory, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            at: documentsDirectory.appendingPathComponent("linked.txt"),
            withDestinationURL: outsideTarget
        )
        XCTAssertEqual(DownloadsCategoryStatistics.statistics(root: root, category: documents).fileCount, 0)

        let linkedCategory = DownloadsCategory(name: "Images")
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent(linkedCategory.name, isDirectory: true),
            withDestinationURL: documentsDirectory
        )
        XCTAssertNil(DownloadsCategoryStatistics.existingDirectory(root: root, category: linkedCategory))
        XCTAssertEqual(DownloadsCategoryStatistics.statistics(root: root, category: linkedCategory).fileCount, 0)
    }

    func testManagedCategoryCollectionIncludesEveryCategoryAndZeroDefaults() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "category-statistics-managed")
        let statistics = DownloadsCategoryStatistics.collect(root: root, categories: DownloadsCategory.managed)

        XCTAssertEqual(statistics.count, 9)
        XCTAssertEqual(Set(statistics.keys), Set(DownloadsCategory.managed.map(\.name)))
        XCTAssertTrue(statistics.values.allSatisfy { $0.fileCount == 0 && $0.totalBytes == 0 })
        XCTAssertTrue(statistics.values.allSatisfy { $0.summary == "0 файлов · 0 Б" })
    }

    func testFileSizesUseDecimalFinderUnitsAndRussianFormatting() {
        XCTAssertEqual(
            DownloadsCategoryFileStatistics(fileCount: 1, totalBytes: 1_000).summary,
            "1 файл · 1 КБ"
        )
        XCTAssertEqual(
            DownloadsCategoryFileStatistics(fileCount: 2, totalBytes: 1_500).summary,
            "2 файла · 1,5 КБ"
        )
        XCTAssertEqual(
            DownloadsCategoryFileStatistics(fileCount: 1, totalBytes: 1_550).summary,
            "1 файл · 1,6 КБ"
        )
        XCTAssertEqual(
            DownloadsCategoryFileStatistics(fileCount: 1, totalBytes: 1_000_000_000).summary,
            "1 файл · 1 ГБ"
        )
        XCTAssertEqual(
            DownloadsCategoryFileStatistics(fileCount: 1, totalBytes: 209_190_912).summary,
            "1 файл · 209,2 МБ"
        )
    }
}
