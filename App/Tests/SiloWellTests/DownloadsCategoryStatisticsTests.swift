import Foundation
import Darwin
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

    func testProgramsCountValidAppBundlesButNotOrdinaryOrSymlinkDirectories() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "category-statistics-apps")
        let programs = root.appendingPathComponent("Программы", isDirectory: true)
        try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: false)
        let app = programs.appendingPathComponent("Synthetic.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let executable = macOS.appendingPathComponent("Fixture")
        try Data(repeating: 1, count: 5).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data(repeating: 2, count: 11).write(to: app.appendingPathComponent("payload"))
        let payloadLink = contents.appendingPathComponent("payload-link")
        let linkResult = "payload".withCString { target in payloadLink.path.withCString { symlink(target, $0) } }
        XCTAssertEqual(linkResult, 0)
        let ordinary = programs.appendingPathComponent("folder.app", isDirectory: true)
        try FileManager.default.createDirectory(at: ordinary, withIntermediateDirectories: false)
        let link = programs.appendingPathComponent("linked.app", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)

        let statistics = DownloadsCategoryStatistics.statistics(root: root, category: DownloadsCategory(name: "Программы"))
        XCTAssertEqual(statistics.fileCount, 1)
        XCTAssertEqual(statistics.totalBytes, Int64(plist.count + 16))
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
