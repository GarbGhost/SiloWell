import Foundation
import XCTest
@testable import SiloWellApp

final class FileReadinessIntegrityTests: XCTestCase {

    func testSameSizeAndTimestampContentChange() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "readiness-integrity")

        let file = directory.appendingPathComponent("document.pdf")
        try Data("AAAA".utf8).write(to: file)

        let originalDate = Date(timeIntervalSince1970: 1_700_000_000)

        try FileManager.default.setAttributes(
            [.modificationDate: originalDate],
            ofItemAtPath: file.path
        )

        var readiness = FileReadiness()
        let start = Date()

        XCTAssertEqual(readiness.check(file, at: start), .observing)
        XCTAssertEqual(
            readiness.check(file, at: start.addingTimeInterval(3)),
            .stabilizing
        )

        // Меняем содержимое, сохраняя размер.
        try Data("BBBB".utf8).write(to: file)

        // Восстанавливаем прежнее время изменения.
        try FileManager.default.setAttributes(
            [.modificationDate: originalDate],
            ofItemAtPath: file.path
        )

        // Без дополнительной проверки содержимого
        // алгоритм может ошибочно считать файл готовым.
        XCTAssertEqual(
            readiness.check(file, at: start.addingTimeInterval(6)),
            .stabilizing,
            "Изменение содержимого должно сбрасывать стабильность"
        )
    }
}
