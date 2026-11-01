import Foundation
import XCTest
@testable import SiloWellApp

final class FileReadinessEdgeTests: XCTestCase {

    private func makeDirectory() throws -> URL {
        try TestFixtureSupport.makeDirectory(for: self, prefix: "readiness-edge")
    }

    func testDeletedFileBecomesUnavailable() throws {
        let directory = try makeDirectory()
        let file = directory.appendingPathComponent("download.pdf")
        try Data("content".utf8).write(to: file)

        var readiness = FileReadiness()
        let start = Date()

        XCTAssertEqual(readiness.check(file, at: start), .observing)

        try FileManager.default.removeItem(at: file)

        XCTAssertEqual(
            readiness.check(file, at: start.addingTimeInterval(6)),
            .unavailable
        )
    }

    func testSymbolicLinkIsRejected() throws {
        let directory = try makeDirectory()
        let original = directory.appendingPathComponent("original.pdf")
        let link = directory.appendingPathComponent("linked.pdf")

        try Data("content".utf8).write(to: original)

        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: original
        )

        var readiness = FileReadiness()

        XCTAssertEqual(readiness.check(link), .unavailable)
    }

    func testSameSizeModificationResetsStability() throws {
        let directory = try makeDirectory()
        let file = directory.appendingPathComponent("document.pdf")

        try Data("AAAA".utf8).write(to: file)

        var readiness = FileReadiness()
        let start = Date()

        XCTAssertEqual(readiness.check(file, at: start), .observing)

        try Data("BBBB".utf8).write(to: file)

        let changedDate = Date().addingTimeInterval(2)
        try FileManager.default.setAttributes(
            [.modificationDate: changedDate],
            ofItemAtPath: file.path
        )

        XCTAssertEqual(
            readiness.check(file, at: start.addingTimeInterval(6)),
            .stabilizing
        )
    }

    func testForgetRestartsObservation() throws {
        let directory = try makeDirectory()
        let file = directory.appendingPathComponent("archive.zip")

        try Data("content".utf8).write(to: file)

        var readiness = FileReadiness()
        let start = Date()

        XCTAssertEqual(readiness.check(file, at: start), .observing)

        readiness.forget(file)

        XCTAssertEqual(
            readiness.check(file, at: start.addingTimeInterval(10)),
            .observing
        )
    }
}
