import Foundation
import XCTest
@testable import SiloWellApp

final class FileReadinessRegressionTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        try TestFixtureSupport.makeDirectory(for: self, prefix: "readiness-regression")
    }

    private func makeAppBundle(in root: URL, name: String = "Fixture.app") throws -> URL {
        let app = root.appendingPathComponent(name, isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture"]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let executable = macOS.appendingPathComponent("Fixture")
        try Data("synthetic binary bytes".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data("initial payload".utf8).write(to: contents.appendingPathComponent("payload"))
        return app
    }

    func testProgressiveWritesKeepFileUnreadyUntilFinalBytesStabilize() throws {
        let directory = try makeDirectory()
        let file = directory.appendingPathComponent("video.mp4")
        try Data("part-1".utf8).write(to: file)

        var readiness = FileReadiness()
        let start = Date(timeIntervalSince1970: 1_700_100_000)
        XCTAssertEqual(readiness.check(file, at: start), .observing)

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("-part-2".utf8))
        try handle.close()
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(2)), .stabilizing)

        let append = try FileHandle(forWritingTo: file)
        try append.seekToEnd()
        try append.write(contentsOf: Data("-final".utf8))
        try append.close()
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(4)), .stabilizing)
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(10)), .stabilizing)
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(12)), .stabilizing)
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(16)), .readyCandidate)
    }

    func testBrowserTemporaryExtensionsAreNeverReadyCandidates() throws {
        let directory = try makeDirectory()
        var readiness = FileReadiness()

        for suffix in ["download", "crdownload", "part", "tmp"] {
            let file = directory.appendingPathComponent("payload.\(suffix.uppercased())")
            try Data("partial".utf8).write(to: file)
            XCTAssertEqual(readiness.check(file), .unavailable, "\(suffix) must remain temporary")
        }
    }

    func testFinalRenameStartsFreshObservationWindow() throws {
        let directory = try makeDirectory()
        let temporary = directory.appendingPathComponent("archive.zip.crdownload")
        let final = directory.appendingPathComponent("archive.zip")
        try Data("downloaded bytes".utf8).write(to: temporary)

        var readiness = FileReadiness()
        let start = Date(timeIntervalSince1970: 1_700_100_100)
        XCTAssertEqual(readiness.check(temporary, at: start), .unavailable)
        try FileManager.default.moveItem(at: temporary, to: final)

        XCTAssertEqual(readiness.check(final, at: start.addingTimeInterval(1)), .observing)
        XCTAssertEqual(readiness.check(final, at: start.addingTimeInterval(7)), .stabilizing)
        XCTAssertEqual(readiness.check(final, at: start.addingTimeInterval(8)), .readyCandidate)
    }

    func testModificationDateChangeRestartsStabilityWindow() throws {
        let directory = try makeDirectory()
        let file = directory.appendingPathComponent("document.pdf")
        try Data("same bytes".utf8).write(to: file)
        let originalDate = Date(timeIntervalSince1970: 1_700_100_200)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: file.path)

        var readiness = FileReadiness()
        let start = Date(timeIntervalSince1970: 1_700_100_300)
        XCTAssertEqual(readiness.check(file, at: start), .observing)
        try FileManager.default.setAttributes(
            [.modificationDate: originalDate.addingTimeInterval(20)],
            ofItemAtPath: file.path
        )

        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(6)), .stabilizing)
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(12)), .stabilizing)
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(14)), .stabilizing)
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(18)), .readyCandidate)
    }

    func testRepeatedWatcherEventsDoNotShortenStabilityWindow() throws {
        let directory = try makeDirectory()
        let file = directory.appendingPathComponent("installer.dmg")
        try Data("complete".utf8).write(to: file)

        var readiness = FileReadiness()
        let start = Date(timeIntervalSince1970: 1_700_100_400)
        XCTAssertEqual(readiness.check(file, at: start), .observing)
        for second in 1...4 {
            XCTAssertEqual(
                readiness.check(file, at: start.addingTimeInterval(TimeInterval(second))),
                .stabilizing
            )
        }
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(5)), .readyCandidate)
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(6)), .readyCandidate)
    }

    func testReplacementAtSamePathCannotInheritPriorStability() throws {
        let directory = try makeDirectory()
        let file = directory.appendingPathComponent("report.pdf")
        let replacement = directory.appendingPathComponent("replacement.tmp")
        let fixedDate = Date(timeIntervalSince1970: 1_700_100_500)
        try Data("original".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: file.path)

        var readiness = FileReadiness()
        let start = Date(timeIntervalSince1970: 1_700_100_600)
        XCTAssertEqual(readiness.check(file, at: start), .observing)

        try Data("different".utf8).write(to: replacement)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: replacement.path)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: replacement, to: file)

        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(6)), .stabilizing)
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(12)), .stabilizing)
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(14)), .stabilizing)
        XCTAssertEqual(readiness.check(file, at: start.addingTimeInterval(18)), .readyCandidate)
    }

    func testDisappearanceAndSymbolicLinkRemainUnavailable() throws {
        let directory = try makeDirectory()
        let file = directory.appendingPathComponent("download.pdf")
        let target = directory.appendingPathComponent("target.pdf")
        let link = directory.appendingPathComponent("linked.pdf")
        try Data("content".utf8).write(to: file)
        try Data("target".utf8).write(to: target)

        var readiness = FileReadiness()
        XCTAssertEqual(readiness.check(file), .observing)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(readiness.check(file), .unavailable)

        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertEqual(readiness.check(link), .unavailable)
    }

    func testValidAppBundleUsesWholeTreeStabilityAndOrdinaryFolderIsIgnored() throws {
        let root = try makeDirectory()
        let app = try makeAppBundle(in: root)
        let ordinary = root.appendingPathComponent("ordinary", isDirectory: true)
        try FileManager.default.createDirectory(at: ordinary, withIntermediateDirectories: false)
        var readiness = FileReadiness()
        let start = Date(timeIntervalSince1970: 1_700_200_000)
        XCTAssertEqual(readiness.check(app, at: start), .observing)
        XCTAssertEqual(readiness.check(app, at: start.addingTimeInterval(3)), .stabilizing)
        XCTAssertEqual(readiness.check(app, at: start.addingTimeInterval(6)), .readyCandidate)
        try Data("changed while copying".utf8).write(to: app.appendingPathComponent("Contents/payload"))
        XCTAssertEqual(readiness.check(app, at: start.addingTimeInterval(8)), .stabilizing)
        XCTAssertEqual(readiness.check(ordinary, at: start), .unavailable)
    }

    func testMalformedAppBundleAndExternalSymlinkNeverBecomeReady() throws {
        let root = try makeDirectory()
        let malformed = root.appendingPathComponent("Broken.app", isDirectory: true)
        try FileManager.default.createDirectory(at: malformed, withIntermediateDirectories: false)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let linked = try makeAppBundle(in: root, name: "Linked.app")
        try FileManager.default.createSymbolicLink(
            at: linked.appendingPathComponent("Contents/External"),
            withDestinationURL: outside
        )
        XCTAssertFalse(AppBundleInspector.isValid(at: malformed))
        XCTAssertFalse(AppBundleInspector.isValid(at: linked))
        var readiness = FileReadiness()
        XCTAssertEqual(readiness.check(malformed), .stabilizing)
        XCTAssertEqual(readiness.check(linked), .stabilizing)
    }
}
