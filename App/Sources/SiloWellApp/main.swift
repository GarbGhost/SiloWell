import Foundation
import ServiceManagement

// Diagnostics must branch before SwiftUI's App.main() creates an NSApplication.
do {
    if LoginItemDiagnosticCommand.isRequested(arguments: CommandLine.arguments) {
        let result = try LoginItemDiagnosticCommand.execute(
            arguments: CommandLine.arguments,
            bundleURL: Bundle.main.bundleURL,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            readStatus: { SMAppService.mainApp.status }
        )
        FileHandle.standardOutput.write(result.output + Data([10]))
        exit(result.exitCode)
    }
    if LoginItemMaintenanceCommand.isRequested(arguments: CommandLine.arguments) {
        let report = try LoginItemMaintenanceCommand.execute(
            arguments: CommandLine.arguments,
            bundleURL: Bundle.main.bundleURL,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            isReviewBuild: Bundle.main.object(forInfoDictionaryKey: SiloWellLaunchConfiguration.reviewKey) as? Bool == true,
            readStatus: { SMAppService.mainApp.status },
            unregister: { try SMAppService.mainApp.unregister() }
        )
        FileHandle.standardOutput.write(report + Data([10]))
        exit(0)
    }
    let configuration = try SiloWellLaunchConfiguration.current.get()
    if let mode = configuration.offlineDownloadsCutoverMode {
        let loginItemStatus = SMAppService.mainApp.status
        FileHandle.standardError.write(Data("SMAppService.mainApp.status=\(loginItemStatus.rawValue)\n".utf8))
        try OfflineDownloadsCutoverCommand.execute(
            mode: mode,
            arguments: CommandLine.arguments,
            bundleURL: Bundle.main.bundleURL,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            loginItemAssessment: OfflineDownloadsCutoverGate.assessLoginItem(reading: { loginItemStatus }),
            undoStateIsTrusted: {
                UserDefaultsMigrationBootstrap.prepare(
                    bundleIdentifier: Bundle.main.bundleIdentifier,
                    isIsolatedTest: false,
                    openLegacyDomain: { try UserDefaultsMigrationBootstrap.openLegacyDefaultsDomain() },
                    openDestination: { UserDefaults.standard }
                ).allowsLiveAutomaticSorting
            }
        )
        FileHandle.standardOutput.write(Data("Offline Downloads cutover maintenance completed.\n".utf8))
    } else if CommandLine.arguments.contains(SiloWellLaunchConfiguration.diagnosticsArgument) {
        let report = try SiloWellLaunchDiagnostics.report(configuration: configuration, bundle: .main)
        FileHandle.standardOutput.write(report + Data([10]))
    } else {
        SiloWellApp.main()
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(2)
}
