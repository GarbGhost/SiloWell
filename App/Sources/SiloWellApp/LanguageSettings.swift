import Foundation
import SwiftUI

protocol LanguagePreferenceStore {
    func string(forKey key: String) -> String?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: LanguagePreferenceStore {}

struct IsolatedLanguagePreferenceStore: LanguagePreferenceStore {
    func string(forKey key: String) -> String? { nil }
    func set(_ value: Any?, forKey key: String) {}
}

enum InterfaceLanguage: String, CaseIterable, Identifiable {
    case system
    case russian
    case english

    /// Languages shown to users. `.system` remains available for reading older
    /// preferences and resolving them to the current macOS language.
    static let selectableLanguages: [InterfaceLanguage] = [.russian, .english]

    var id: String { rawValue }

    func displayName(locale: Locale) -> String {
        switch self {
        case .system: SiloWellLocalization.text("language.system", locale: locale)
        case .russian: SiloWellLocalization.text("language.russian", locale: locale)
        case .english: SiloWellLocalization.text("language.english", locale: locale)
        }
    }

    var resolvedLocale: Locale {
        switch self {
        case .system: Locale.autoupdatingCurrent
        case .russian: Locale(identifier: "ru")
        case .english: Locale(identifier: "en")
        }
    }

    var resolvedLanguage: InterfaceLanguage {
        guard self == .system else { return self }
        let identifier = Locale.autoupdatingCurrent.language.languageCode?.identifier ?? "en"
        return identifier.hasPrefix("ru") ? .russian : .english
    }
}

@MainActor
final class LanguageSettings: ObservableObject {
    static let defaultsKey = "tactra.interfaceLanguage"

    @Published var language: InterfaceLanguage {
        didSet {
            let key = UserDefaultsMigration.activeKey(forLegacyKey: Self.defaultsKey, bundleIdentifier: bundleIdentifier)
            if language == .system { preferences.set(nil, forKey: key) }
            else { preferences.set(language.rawValue, forKey: key) }
        }
    }

    private let preferences: LanguagePreferenceStore
    private let bundleIdentifier: String?

    init(isIsolatedTest: Bool = CommandLine.arguments.contains(DownloadsRuntimeContext.testModeArgument),
         preferences: LanguagePreferenceStore? = nil,
         bundleIdentifier: String? = Bundle.main.bundleIdentifier) {
        self.preferences = preferences ?? (isIsolatedTest ? IsolatedLanguagePreferenceStore() : UserDefaults.standard)
        self.bundleIdentifier = bundleIdentifier
        let key = UserDefaultsMigration.activeKey(forLegacyKey: Self.defaultsKey, bundleIdentifier: bundleIdentifier)
        language = InterfaceLanguage(rawValue: self.preferences.string(forKey: key) ?? "") ?? .system
    }

    var locale: Locale { language.resolvedLocale }
}
