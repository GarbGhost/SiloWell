import Foundation

enum AppVersionMetadata {
    static func displayText(from info: [String: Any]) -> String? {
        guard let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String else { return nil }
        let cleanVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBuild = build.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanVersion.isEmpty, !cleanBuild.isEmpty else { return nil }
        return "v\(cleanVersion) · build \(cleanBuild)"
    }
}
