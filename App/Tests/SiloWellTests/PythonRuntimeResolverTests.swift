import Foundation
import XCTest
@testable import SiloWellApp

final class PythonRuntimeResolverTests: XCTestCase {
    func testResolverUsesAnExecutablePythonOnTheProvidedPath() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "python-runtime")
        let executable = directory.appendingPathComponent("python3")
        XCTAssertTrue(FileManager.default.createFile(atPath: executable.path, contents: Data()))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        let resolved = PythonRuntimeResolver.resolve(
            pathEnvironment: directory.path,
            supportsRuntime: { $0 == executable.path }
        )

        XCTAssertEqual(resolved, executable.path)
    }

    func testResolverRejectsAnIncompatibleInterpreter() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "python-runtime-old")
        let executable = directory.appendingPathComponent("python3")
        XCTAssertTrue(FileManager.default.createFile(atPath: executable.path, contents: Data()))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        let resolved = PythonRuntimeResolver.resolve(
            pathEnvironment: directory.path,
            supportsRuntime: { _ in false }
        )

        XCTAssertNil(resolved)
    }
}
