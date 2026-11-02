import Foundation

// Diagnostics must branch before SwiftUI's App.main() creates an NSApplication.
do {
    let configuration = try SiloWellLaunchConfiguration.current.get()
    if let mode = configuration.offlineDownloadsCutoverMode {
        let loginItemStatus = MainActor.assumeIsolated { SystemLoginItemService().status }
        try OfflineDownloadsCutoverCommand.execute(
            mode: mode,
            arguments: CommandLine.arguments,
            bundleURL: Bundle.main.bundleURL,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            loginItemIsEnabled: loginItemStatus != .notRegistered,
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
