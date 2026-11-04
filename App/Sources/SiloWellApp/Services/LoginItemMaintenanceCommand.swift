import Foundation
import ServiceManagement

/// Explicit maintenance only. Never constructs settings, storage, GUI or an Engine.
enum LoginItemMaintenanceCommand {
    static let argument = "--disable-login-item"
    static let confirmationArgument = "--confirm-disable-login-item"

    static func isRequested(arguments: [String]) -> Bool {
        arguments.contains { $0.hasPrefix(argument) || $0.hasPrefix(confirmationArgument) }
    }

    enum Failure: LocalizedError {
        case invalidInvocation
        case installedAppRequired
        case statusUnconfirmed(String)

        var errorDescription: String? {
            switch self {
            case .invalidInvocation:
                "Используйте только --disable-login-item --confirm-disable-login-item. / Use only --disable-login-item --confirm-disable-login-item."
            case .installedAppRequired:
                "Команда доступна только установленной production SiloWell. / This command requires the installed production SiloWell."
            case .statusUnconfirmed(let details):
                "Отключение автозапуска не подтверждено; перенос не выполнялся. / Login item disablement is unconfirmed; no migration performed. \(details)"
            }
        }
    }

    static func execute(
        arguments: [String], bundleURL: URL, bundleIdentifier: String?, isReviewBuild: Bool,
        readStatus: () -> SMAppService.Status,
        unregister: () throws -> Void
    ) throws -> Data {
        let flags = Array(arguments.dropFirst())
        guard flags.count == 2, Set(flags) == Set([argument, confirmationArgument]) else {
            throw Failure.invalidInvocation
        }
        guard !isReviewBuild,
              bundleURL.standardizedFileURL.path == "/Applications/SiloWell.app",
              bundleIdentifier == "com.silowell.app" else {
            throw Failure.installedAppRequired
        }
        let before = readStatus()
        var unregisterError: String?
        if before != .notRegistered {
            do { try unregister() }
            catch {
                let error = error as NSError
                unregisterError = "\(error.domain):\(error.code)"
            }
        }
        // Even JobNotFound is not proof of the final registration state.
        let after = readStatus()
        guard after == .notRegistered else {
            throw Failure.statusUnconfirmed(
                "before=\(before.rawValue), after=\(after.rawValue), unregisterError=\(unregisterError ?? "none")"
            )
        }
        var report: [String: Any] = [
            "before": before.rawValue, "after": after.rawValue,
            "unregisterAttempted": before != .notRegistered,
            "guiStarted": false, "engineStarted": false, "migrationPerformed": false
        ]
        if let unregisterError { report["unregisterError"] = unregisterError }
        return try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    }
}

/// Read-only status reporting. This type has no registration or migration hooks.
enum LoginItemDiagnosticCommand {
    static let argument = "--diagnose-login-item"

    struct Result {
        let output: Data
        let exitCode: Int32
    }

    enum Failure: LocalizedError {
        case invalidInvocation

        var errorDescription: String? {
            "Используйте только --diagnose-login-item без дополнительных параметров. / Use only --diagnose-login-item without additional arguments."
        }
    }

    static func isRequested(arguments: [String]) -> Bool {
        arguments.contains { $0.hasPrefix(argument) }
    }

    static func execute(
        arguments: [String], bundleURL: URL, bundleIdentifier: String?,
        readStatus: () throws -> SMAppService.Status
    ) throws -> Result {
        guard Array(arguments.dropFirst()) == [argument] else {
            throw Failure.invalidInvocation
        }

        var report: [String: Any] = [
            "command": "diagnose-login-item",
            "bundleIdentifier": bundleIdentifier as Any? ?? NSNull(),
            "bundlePath": bundleURL.standardizedFileURL.path
        ]
        do {
            let status = try readStatus()
            let statusName: String
            let recognized: Bool
            switch status {
            case .notRegistered: statusName = "notRegistered"; recognized = true
            case .enabled: statusName = "enabled"; recognized = true
            case .requiresApproval: statusName = "requiresApproval"; recognized = true
            case .notFound: statusName = "notFound"; recognized = true
            @unknown default: statusName = "unknown"; recognized = false
            }
            report["status"] = statusName
            report["rawValue"] = status.rawValue
            report["recognized"] = recognized
            return Result(
                output: try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
                exitCode: recognized ? 0 : 2
            )
        } catch let error as Failure {
            throw error
        } catch {
            report["status"] = "unavailable"
            report["rawValue"] = NSNull()
            report["recognized"] = false
            report["error"] = error.localizedDescription
            return Result(
                output: try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
                exitCode: 2
            )
        }
    }
}
