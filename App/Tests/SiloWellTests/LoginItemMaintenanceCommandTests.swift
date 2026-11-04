import Foundation
import ServiceManagement
import XCTest
@testable import SiloWellApp

final class LoginItemMaintenanceCommandTests: XCTestCase {
    private let flags = ["SiloWell", "--disable-login-item", "--confirm-disable-login-item"]

    func testUnregistersOnceAndRechecksStatus() throws {
        var status = SMAppService.Status.notFound
        var calls = 0
        let report = try run(readStatus: { status }, unregister: {
            calls += 1
            status = .notRegistered
        })
        XCTAssertEqual(calls, 1)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: report) as? [String: Any])
        XCTAssertEqual(json["after"] as? Int, SMAppService.Status.notRegistered.rawValue)
        XCTAssertEqual(json["migrationPerformed"] as? Bool, false)
    }

    func testAlreadyDisabledDoesNotMutateService() throws {
        var calls = 0
        _ = try run(readStatus: { .notRegistered }, unregister: { calls += 1 })
        XCTAssertEqual(calls, 0)
    }

    func testSuccessfulCallWithUnconfirmedStatusStillFails() {
        for status: SMAppService.Status in [.enabled, .requiresApproval, .notFound] {
            XCTAssertThrowsError(try run(readStatus: { status }, unregister: {}))
        }
    }

    func testJobNotFoundDoesNotBypassStatusCheck() {
        XCTAssertThrowsError(try run(readStatus: { .notFound }, unregister: {
            throw NSError(domain: kSMErrorDomainFramework as String, code: Int(kSMErrorJobNotFound))
        })) { error in
            XCTAssertTrue(error.localizedDescription.contains("before=3, after=3"))
            XCTAssertTrue(error.localizedDescription.contains("unregisterError="))
        }
    }

    func testErrorIsReportedWhenFinalStatusConfirmsDisabled() throws {
        var reads = 0
        let data = try run(readStatus: {
            reads += 1
            return reads == 1 ? .notFound : .notRegistered
        }, unregister: {
            throw NSError(domain: kSMErrorDomainFramework as String, code: Int(kSMErrorJobNotFound))
        })
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(json["unregisterError"])
        XCTAssertEqual(reads, 2)
    }

    func testInvalidArgumentsFailBeforeServiceAccess() {
        let invalid = [
            ["SiloWell", "--disable-login-item"],
            flags + ["--downloads-test-mode"],
            flags + ["--downloads-storage-cutover-prepare"],
            ["SiloWell", "--disable-login-item=true", "--confirm-disable-login-item"],
            ["SiloWell", "--confirm-disable-login-item", "--confirm-disable-login-item"]
        ]
        for arguments in invalid {
            XCTAssertThrowsError(try run(arguments: arguments, readStatus: {
                XCTFail("Invalid invocation accessed system service")
                return .notRegistered
            }, unregister: { XCTFail("Invalid invocation mutated service") }))
        }
        XCTAssertTrue(LoginItemMaintenanceCommand.isRequested(arguments: invalid[3]))
        XCTAssertFalse(LoginItemMaintenanceCommand.isRequested(arguments: ["SiloWell", "--diagnose-launch"]))
    }

    func testNonInstalledLegacyAndReviewBundlesFailBeforeServiceAccess() {
        for (path, identifier, review) in [
            ("/synthetic/SiloWell.app", "com.silowell.app", false),
            ("/Applications/SiloWell.app", "com.tactra.app", false),
            ("/Applications/SiloWell.app", "com.silowell.app", true)
        ] {
            XCTAssertThrowsError(try LoginItemMaintenanceCommand.execute(
                arguments: flags, bundleURL: URL(fileURLWithPath: path),
                bundleIdentifier: identifier, isReviewBuild: review,
                readStatus: { XCTFail("Rejected bundle accessed service"); return .notRegistered },
                unregister: { XCTFail("Rejected bundle mutated service") }
            ))
        }
    }

    private func run(
        arguments: [String]? = nil,
        readStatus: () -> SMAppService.Status, unregister: () throws -> Void
    ) throws -> Data {
        try LoginItemMaintenanceCommand.execute(
            arguments: arguments ?? flags,
            bundleURL: URL(fileURLWithPath: "/Applications/SiloWell.app"),
            bundleIdentifier: "com.silowell.app", isReviewBuild: false,
            readStatus: readStatus, unregister: unregister
        )
    }
}

final class LoginItemDiagnosticCommandTests: XCTestCase {
    func testReportsEveryKnownStatusAndBundleIdentity() throws {
        let cases: [(SMAppService.Status, String)] = [
            (.notRegistered, "notRegistered"),
            (.enabled, "enabled"),
            (.requiresApproval, "requiresApproval"),
            (.notFound, "notFound")
        ]
        for (status, name) in cases {
            var reads = 0
            let result = try LoginItemDiagnosticCommand.execute(
                arguments: ["SiloWell", "--diagnose-login-item"],
                bundleURL: URL(fileURLWithPath: "/Applications/SiloWell.app"),
                bundleIdentifier: "com.silowell.app",
                readStatus: { reads += 1; return status }
            )
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: result.output) as? [String: Any])
            XCTAssertEqual(result.exitCode, 0)
            XCTAssertEqual(json["status"] as? String, name)
            XCTAssertEqual(json["rawValue"] as? Int, status.rawValue)
            XCTAssertEqual(json["recognized"] as? Bool, true)
            XCTAssertEqual(json["bundleIdentifier"] as? String, "com.silowell.app")
            XCTAssertEqual(json["bundlePath"] as? String, "/Applications/SiloWell.app")
            XCTAssertEqual(reads, 1)
        }
    }

    func testUnknownStatusIsReportedAndHasFailureExitCode() throws {
        let unknown = try XCTUnwrap(SMAppService.Status(rawValue: 999))
        let result = try LoginItemDiagnosticCommand.execute(
            arguments: ["SiloWell", "--diagnose-login-item"],
            bundleURL: URL(fileURLWithPath: "/synthetic/SiloWell.app"),
            bundleIdentifier: "com.silowell.app",
            readStatus: { unknown }
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: result.output) as? [String: Any])
        XCTAssertEqual(result.exitCode, 2)
        XCTAssertEqual(json["status"] as? String, "unknown")
        XCTAssertEqual(json["rawValue"] as? Int, 999)
        XCTAssertEqual(json["recognized"] as? Bool, false)
    }

    func testReadErrorIsReportedWithoutTreatingItAsDisabled() throws {
        enum ReadFailure: LocalizedError {
            case unavailable
            var errorDescription: String? { "synthetic status read failure" }
        }
        let result = try LoginItemDiagnosticCommand.execute(
            arguments: ["SiloWell", "--diagnose-login-item"],
            bundleURL: URL(fileURLWithPath: "/synthetic/SiloWell.app"),
            bundleIdentifier: nil,
            readStatus: { throw ReadFailure.unavailable }
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: result.output) as? [String: Any])
        XCTAssertEqual(result.exitCode, 2)
        XCTAssertEqual(json["status"] as? String, "unavailable")
        XCTAssertEqual(json["recognized"] as? Bool, false)
        XCTAssertEqual(json["bundleIdentifier"] as? String, nil)
        XCTAssertEqual(json["error"] as? String, "synthetic status read failure")
    }

    func testInvalidArgumentCombinationsFailBeforeReadingStatus() {
        let invalid = [
            ["SiloWell", "--diagnose-login-item", "--disable-login-item"],
            ["SiloWell", "--diagnose-login-item=true"],
            ["SiloWell", "--diagnose-login-item", "--downloads-storage-cutover-prepare"]
        ]
        for arguments in invalid {
            XCTAssertTrue(LoginItemDiagnosticCommand.isRequested(arguments: arguments))
            XCTAssertThrowsError(try LoginItemDiagnosticCommand.execute(
                arguments: arguments,
                bundleURL: URL(fileURLWithPath: "/synthetic/SiloWell.app"),
                bundleIdentifier: "com.silowell.app",
                readStatus: { XCTFail("Invalid arguments read ServiceManagement status"); return .notRegistered }
            ))
        }
        XCTAssertFalse(LoginItemDiagnosticCommand.isRequested(arguments: ["SiloWell", "--diagnose-launch"]))
    }
}
