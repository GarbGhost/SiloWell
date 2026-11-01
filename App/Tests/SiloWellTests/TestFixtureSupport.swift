import Foundation
import XCTest
@testable import SiloWellApp

enum TestFixtureSupport {
    static func makeDirectory(for testCase: XCTestCase, prefix: String) throws -> URL {
        let fileManager = FileManager.default
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let sandboxRoot = projectRoot
            .appendingPathComponent("Tests", isDirectory: true)
            .appendingPathComponent("DownloadsSandbox", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let fixtureParent = sandboxRoot.appendingPathComponent("Temp", isDirectory: true)

        guard sandboxRoot.path.hasPrefix(projectRoot.path + "/") else {
            throw NSError(
                domain: "SiloWellTests.Fixture",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Fixture sandbox escaped the project root: \(sandboxRoot.path)"]
            )
        }

        let parentBeforeCreation = fixtureParent.resolvingSymlinksInPath().standardizedFileURL
        guard parentBeforeCreation.path.hasPrefix(sandboxRoot.path + "/") else {
            throw NSError(
                domain: "SiloWellTests.Fixture",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Fixture parent escaped DownloadsSandbox: \(parentBeforeCreation.path)"]
            )
        }

        try fileManager.createDirectory(at: fixtureParent, withIntermediateDirectories: true)
        let resolvedParent = fixtureParent.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedParent.path.hasPrefix(sandboxRoot.path + "/") else {
            throw NSError(
                domain: "SiloWellTests.Fixture",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Fixture parent escaped DownloadsSandbox: \(resolvedParent.path)"]
            )
        }

        let directory = fixtureParent.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        let resolvedDirectory = directory.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedDirectory.path.hasPrefix(sandboxRoot.path + "/") else {
            try? fileManager.removeItem(at: directory)
            throw NSError(
                domain: "SiloWellTests.Fixture",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Fixture escaped DownloadsSandbox: \(resolvedDirectory.path)"]
            )
        }

        print("TEST_FIXTURE_PATH=\(resolvedDirectory.path)")
        testCase.addTeardownBlock {
            if fileManager.fileExists(atPath: directory.path) {
                try fileManager.removeItem(at: directory)
            }
        }
        return directory
    }
    static func downloadsDirectory(for testCase: XCTestCase) throws -> URL {
        let fileManager = FileManager.default
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let sandboxRoot = projectRoot
            .appendingPathComponent("Tests", isDirectory: true)
            .appendingPathComponent("DownloadsSandbox", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard sandboxRoot.path.hasPrefix(projectRoot.path + "/") else {
            throw NSError(
                domain: "SiloWellTests.Fixture",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Downloads sandbox escaped the project root: \(sandboxRoot.path)"]
            )
        }

        try fileManager.createDirectory(at: sandboxRoot, withIntermediateDirectories: true)
        let directory = sandboxRoot.appendingPathComponent("Downloads", isDirectory: true)
        let createdDirectory = !fileManager.fileExists(atPath: directory.path)
        if !createdDirectory {
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw NSError(
                    domain: "SiloWellTests.Fixture",
                    code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "Refusing unsafe Downloads sandbox: \(directory.path)"]
                )
            }
        } else {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        }

        let resolved = directory.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(sandboxRoot.path + "/") else {
            throw NSError(
                domain: "SiloWellTests.Fixture",
                code: 6,
                userInfo: [NSLocalizedDescriptionKey: "Downloads directory escaped sandbox: \(resolved.path)"]
            )
        }
        print("TEST_FIXTURE_PATH=\(resolved.path)")
        if createdDirectory {
            testCase.addTeardownBlock {
                guard fileManager.fileExists(atPath: directory.path),
                      let entries = try? fileManager.contentsOfDirectory(atPath: directory.path),
                      entries.isEmpty
                else { return }
                try fileManager.removeItem(at: directory)
            }
        }
        return directory
    }

}

final class InMemoryDownloadsPreferenceStore: DownloadsPreferenceStore {
    private var values: [String: Any] = [:]

    func set(_ value: Any?, forKey defaultName: String) {
        values[defaultName] = value
    }

    func stringArray(forKey defaultName: String) -> [String]? {
        values[defaultName] as? [String]
    }
}
