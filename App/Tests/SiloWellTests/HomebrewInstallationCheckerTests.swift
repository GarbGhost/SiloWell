import Foundation
import XCTest
@testable import SiloWellApp

final class HomebrewInstallationCheckerTests: XCTestCase {
    func testMissingHomebrewIsReportedWhenNoCandidateExists() {
        let checker = HomebrewInstallationChecker(environment: ["PATH": ""], fixedPaths: [])
        XCTAssertEqual(checker.check(), .missing)
    }

    func testExecutableOnPathReturnsVersionAndResolvedPath() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-installed")
        let brew = try makeBrew(in: directory, body: "echo Homebrew 4.5.1")
        let checker = HomebrewInstallationChecker(environment: ["PATH": directory.path], fixedPaths: [])
        XCTAssertEqual(checker.check(), .installed(version: "4.5.1", path: brew.path))
    }

    func testConfiguredStandardHomebrewPathIsCheckedWithoutPATH() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-standard-path")
        let brew = try makeBrew(in: directory, body: "echo Homebrew 4.6.0")
        let checker = HomebrewInstallationChecker(environment: ["PATH": ""], fixedPaths: [brew.path])
        XCTAssertEqual(checker.check(), .installed(version: "4.6.0", path: brew.path))
    }

    func testExistingButMalformedOrFailingExecutableIsReportedBroken() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-broken")
        _ = try makeBrew(in: directory, body: "echo unexpected-output; exit 9")
        let checker = HomebrewInstallationChecker(environment: ["PATH": directory.path], fixedPaths: [])
        XCTAssertEqual(checker.check(), .broken)
    }

    func testEmptyOutputAndNonzeroExitAreReportedBroken() throws {
        let emptyDirectory = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-empty")
        _ = try makeBrew(in: emptyDirectory, body: "exit 0")
        let emptyChecker = HomebrewInstallationChecker(environment: ["PATH": emptyDirectory.path], fixedPaths: [])
        XCTAssertEqual(emptyChecker.check(), .broken)

        let failingDirectory = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-nonzero")
        _ = try makeBrew(in: failingDirectory, body: "echo Homebrew 4.5.1; exit 7")
        let failingChecker = HomebrewInstallationChecker(environment: ["PATH": failingDirectory.path], fixedPaths: [])
        XCTAssertEqual(failingChecker.check(), .broken)
    }

    func testNonExecutableCandidateIsNeverStarted() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-not-executable")
        let marker = directory.appendingPathComponent("executed")
        let script = try makeBrew(in: directory, body: "touch '\(marker.path)'; echo Homebrew 4.5.1")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: script.path)
        let checker = HomebrewInstallationChecker(environment: ["PATH": directory.path], fixedPaths: [])
        XCTAssertEqual(checker.check(), .broken)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testTimeoutIsReportedBroken() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-timeout")
        _ = try makeBrew(in: directory, body: "exec /bin/sleep 5")
        let checker = HomebrewInstallationChecker(environment: ["PATH": directory.path], timeout: 0.1, fixedPaths: [])
        XCTAssertEqual(checker.check(), HomebrewCheckResult.broken)
    }

    func testSymlinkResolvingInsideTrustedPrefixIsAccepted() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-symlink")
        let repositoryBin = directory.appendingPathComponent("Homebrew/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryBin, withIntermediateDirectories: true)
        let target = try makeBrew(in: repositoryBin, body: "echo Homebrew 4.5.1")
        let link = directory.appendingPathComponent("brew")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let checker = HomebrewInstallationChecker(environment: ["PATH": directory.path], fixedPaths: [])
        XCTAssertEqual(checker.candidates(), [link])
        XCTAssertEqual(checker.check(), .installed(version: "4.5.1", path: link.path))
    }

    func testSymlinkEscapingTrustedPrefixIsNotExecuted() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-untrusted-link")
        let external = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-link-target")
        let target = try makeBrew(in: external, body: "echo Homebrew 4.5.1")
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("brew"), withDestinationURL: target)
        let checker = HomebrewInstallationChecker(environment: ["PATH": directory.path], fixedPaths: [])
        XCTAssertTrue(checker.candidates().isEmpty)
        XCTAssertEqual(checker.check(), .broken)
    }

    func testDanglingSymlinkIsFoundButNeverExecuted() throws {
        let directory = try TestFixtureSupport.makeDirectory(for: self, prefix: "homebrew-checker-dangling-link")
        let link = directory.appendingPathComponent("brew")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: directory.appendingPathComponent("missing-target").path)
        let checker = HomebrewInstallationChecker(environment: ["PATH": directory.path], fixedPaths: [])
        XCTAssertEqual(checker.check(), .broken)
    }

    func testSyntheticReviewNeverCallsLiveChecker() {
        let synthetic = HomebrewCheckResult.installed(version: "4.5.0", path: "/synthetic/brew")
        var liveCheckCalled = false
        let result = HomebrewCheckPolicy.result(isSyntheticReview: true, syntheticResult: synthetic) {
            liveCheckCalled = true
            return .missing
        }
        XCTAssertEqual(result, synthetic)
        XCTAssertFalse(liveCheckCalled)
    }

    func testVersionParserRequiresHomebrewVersionOutput() {
        XCTAssertEqual(HomebrewInstallationChecker.version(in: "Homebrew 4.5.0\n"), "4.5.0")
        XCTAssertNil(HomebrewInstallationChecker.version(in: "brew 4.5.0"))
    }

    func testCopyOnlyInstallationCommandIsTheRequestedOfficialCommand() {
        XCTAssertEqual(HomebrewInstallationChecker.installCommand,
                       #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#)
    }

    private func makeBrew(in directory: URL, name: String = "brew", body: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}
