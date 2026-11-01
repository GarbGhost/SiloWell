import Foundation
import XCTest
@testable import SiloWellApp

final class FileReadinessTests: XCTestCase {

    private func temporaryFile(
        named name: String,
        contents: String = "test"
    ) throws -> URL {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "readiness")
        let file = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: file)

        return file
    }

    func testNewFileStartsObserving() throws {
        let file = try temporaryFile(named: "document.pdf")
        var readiness = FileReadiness()
        let start = Date()

        XCTAssertEqual(
            readiness.check(file, at: start),
            .observing
        )
    }

    func testStableFileBecomesReadyCandidate() throws {
        let file = try temporaryFile(named: "photo.jpg")
        var readiness = FileReadiness()
        let start = Date()

        XCTAssertEqual(readiness.check(file, at: start), .observing)
        XCTAssertEqual(
            readiness.check(file, at: start.addingTimeInterval(3)),
            .stabilizing
        )
        XCTAssertEqual(
            readiness.check(file, at: start.addingTimeInterval(6)),
            .readyCandidate
        )
    }

    func testFileModificationResetsStability() throws {
        let file = try temporaryFile(named: "video.mp4")
        var readiness = FileReadiness()
        let start = Date()

        XCTAssertEqual(readiness.check(file, at: start), .observing)

        try Data("updated-content".utf8).write(to: file)

        XCTAssertEqual(
            readiness.check(file, at: start.addingTimeInterval(6)),
            .stabilizing
        )
    }

    func testTemporaryDownloadIsUnavailable() throws {
        let file = try temporaryFile(named: "archive.crdownload")
        var readiness = FileReadiness()

        XCTAssertEqual(readiness.check(file), .unavailable)
    }

    func testMultipleFilesTrackedIndependently() throws {
        let first = try temporaryFile(named: "first.pdf")
        let second = try temporaryFile(named: "second.zip")

        var readiness = FileReadiness()
        let start = Date()

        XCTAssertEqual(readiness.check(first, at: start), .observing)

        XCTAssertEqual(
            readiness.check(first, at: start.addingTimeInterval(3)),
            .stabilizing
        )

        XCTAssertEqual(
            readiness.check(second, at: start.addingTimeInterval(3)),
            .observing
        )

        XCTAssertEqual(
            readiness.check(first, at: start.addingTimeInterval(6)),
            .readyCandidate
        )

        XCTAssertEqual(
            readiness.check(second, at: start.addingTimeInterval(6)),
            .stabilizing
        )
    }
}
