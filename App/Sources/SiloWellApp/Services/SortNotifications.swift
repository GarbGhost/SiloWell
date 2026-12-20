import Foundation
import UserNotifications

enum SortNotifications {
    static let defaultsKey = "silowell.notifications.sortedFilesEnabled"

    private static var hasAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    static func isEnabled(isTestMode: Bool) -> Bool {
        guard !isTestMode else { return false }
        return UserDefaults.standard.bool(forKey: defaultsKey)
    }

    static func requestPermissionIfNeeded(isTestMode: Bool) {
        guard !isTestMode, hasAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    static func postFileSorted(fileName: String, summary: String, isTestMode: Bool) {
        guard isEnabled(isTestMode: isTestMode), hasAppBundle else { return }
        guard summary.contains("Перемещено:") else { return }

        let content = UNMutableNotificationContent()
        content.title = "SiloWell"
        content.body = summary
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "silowell.sorted.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
