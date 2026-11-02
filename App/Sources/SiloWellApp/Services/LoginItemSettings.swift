import Foundation
import ServiceManagement

enum LoginItemStatus: Equatable {
    case enabled
    case notRegistered
    case requiresApproval
    case unavailable
}

@MainActor
protocol LoginItemService {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
}

struct SystemLoginItemService: LoginItemService {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .notRegistered: .notRegistered
        case .requiresApproval: .requiresApproval
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

@MainActor
final class LoginItemSettingsModel: ObservableObject {
    @Published private(set) var status: LoginItemStatus
    @Published var errorMessage: String?
    let isAvailable: Bool
    let unavailableMessage: String?
    private let isTestMode: Bool
    private let service: LoginItemService

    init(isTestMode: Bool, bundleURL: URL, bundleIdentifier: String?, service: LoginItemService? = nil) {
        self.service = service ?? SystemLoginItemService()
        self.isTestMode = isTestMode
        let installedPath = "/Applications/SiloWell.app"
        let isInstalled = bundleURL.standardizedFileURL.path == installedPath && bundleIdentifier == "com.silowell.app"
        isAvailable = !isTestMode && isInstalled
        unavailableMessage = isTestMode ? "Доступно только в установленной версии" : (isInstalled ? nil : "Автозапуск доступен только для приложения в /Applications")
        status = isAvailable ? self.service.status : .notRegistered
    }

    var isEnabled: Bool { isAvailable && status == .enabled }

    var statusMessage: String {
        guard isAvailable else { return unavailableMessage ?? "Недоступно" }
        return switch status {
        case .enabled: "Запуск при входе включён"
        case .notRegistered: "Запуск при входе выключен"
        case .requiresApproval: "Требуется разрешение в настройках системы → Основные → Объекты входа"
        case .unavailable: "Служба автозапуска недоступна"
        }
    }

    func localizedStatusMessage(locale: Locale) -> String {
        guard isAvailable else {
            return SiloWellLocalization.text(isTestMode ? "login.installedOnly" : "login.unavailable", locale: locale)
        }
        switch status {
        case .enabled: return SiloWellLocalization.text("login.enabled", locale: locale)
        case .notRegistered: return SiloWellLocalization.text("login.disabled", locale: locale)
        case .requiresApproval: return SiloWellLocalization.text("login.approval", locale: locale)
        case .unavailable: return SiloWellLocalization.text("login.serviceUnavailable", locale: locale)
        }
    }

    func localizedErrorMessage(locale: Locale) -> String? {
        guard let errorMessage else { return nil }
        if errorMessage.hasPrefix("macOS требует подтверждения.") {
            return SiloWellLocalization.text("login.requiresConfirmation", locale: locale)
        }
        let prefix = "Не удалось изменить запуск при входе: "
        if errorMessage.hasPrefix(prefix) {
            let detail = String(errorMessage.dropFirst(prefix.count))
            return String(format: SiloWellLocalization.text("login.changeFailed", locale: locale), locale: locale, detail)
        }
        return errorMessage
    }

    func refresh() {
        guard isAvailable else { status = .notRegistered; return }
        status = service.status
    }

    func setEnabled(_ enabled: Bool) {
        guard isAvailable else { return }
        do {
            if enabled { try service.register() } else { try service.unregister() }
            refresh()
            if status == .requiresApproval {
                errorMessage = "macOS требует подтверждения. Разрешите SiloWell в настройках системы → Основные → Объекты входа."
            }
        } catch {
            refresh()
            errorMessage = "Не удалось изменить запуск при входе: \(error.localizedDescription)"
        }
    }
}
