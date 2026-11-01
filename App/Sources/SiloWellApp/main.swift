import Foundation

// Diagnostics must branch before SwiftUI's App.main() creates an NSApplication.
do {
    let configuration = try SiloWellLaunchConfiguration.current.get()
    if CommandLine.arguments.contains(SiloWellLaunchConfiguration.diagnosticsArgument) {
        let report = try SiloWellLaunchDiagnostics.report(configuration: configuration, bundle: .main)
        FileHandle.standardOutput.write(report + Data([10]))
    } else {
        SiloWellApp.main()
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(2)
}
