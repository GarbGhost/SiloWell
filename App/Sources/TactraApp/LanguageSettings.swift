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
            if language == .system { preferences.set(nil, forKey: Self.defaultsKey) }
            else { preferences.set(language.rawValue, forKey: Self.defaultsKey) }
        }
    }

    private let preferences: LanguagePreferenceStore

    init(isIsolatedTest: Bool = CommandLine.arguments.contains(DownloadsRuntimeContext.testModeArgument),
         preferences: LanguagePreferenceStore? = nil) {
        self.preferences = preferences ?? (isIsolatedTest ? IsolatedLanguagePreferenceStore() : UserDefaults.standard)
        language = InterfaceLanguage(rawValue: self.preferences.string(forKey: Self.defaultsKey) ?? "") ?? .system
    }

    var locale: Locale { language.resolvedLocale }
}
