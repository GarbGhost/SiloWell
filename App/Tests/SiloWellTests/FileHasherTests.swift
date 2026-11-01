import Foundation
import XCTest
@testable import SiloWellApp

final class FileHasherTests: XCTestCase {

    private func makeDirectory() throws -> URL {
        try TestFixtureSupport.makeDirectory(for: self, prefix: "file-hasher")
    }

    func testEmptyFile() throws {
        let file = try makeDirectory()
            .appendingPathComponent("empty.txt")

        try Data().write(to: file)

        XCTAssertEqual(
            try FileHasher.sha256(at: file),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
    }

    func testKnownContent() throws {
        let file = try makeDirectory()
            .appendingPathComponent("hello.txt")

        try Data("abc".utf8).write(to: file)

        XCTAssertEqual(
            try FileHasher.sha256(at: file, chunkSize: 2),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testLargeFileStreaming() throws {
        let file = try makeDirectory()
            .appendingPathComponent("large.bin")

        let handle = try FileHandle(forWritingTo: {
            FileManager.default.createFile(
                atPath: file.path,
                contents: nil
            )
            return file
        }())

        let block = Data(repeating: 0x42, count: 1024 * 1024)

        for _ in 0..<34 {
            try handle.write(contentsOf: block)
        }

        try handle.close()

        let first = try FileHasher.sha256(at: file)
        let second = try FileHasher.sha256(
            at: file,
            chunkSize: 256 * 1024
        )

        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 64)
    }

    func testSymbolicLinkRejected() throws {
        let directory = try makeDirectory()
        let original = directory.appendingPathComponent("original.txt")
        let link = directory.appendingPathComponent("link.txt")

        try Data("abc".utf8).write(to: original)

        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: original
        )

        XCTAssertThrowsError(
            try FileHasher.sha256(at: link)
        )
    }
}
