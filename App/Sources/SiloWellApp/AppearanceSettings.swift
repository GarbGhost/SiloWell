import SwiftUI
import AppKit
import CoreFoundation

protocol AppearancePreferenceStore {
    func string(forKey defaultName: String) -> String?
    func double(forKey defaultName: String) -> Double?
    func set(_ value: Any?, forKey defaultName: String)
}

extension UserDefaults: AppearancePreferenceStore {}
extension UserDefaults {
    func double(forKey defaultName: String) -> Double? {
        guard let number = object(forKey: defaultName) as? NSNumber,
              CFGetTypeID(number) == CFNumberGetTypeID() else { return nil }
        return number.doubleValue
    }
}

struct IsolatedAppearancePreferenceStore: AppearancePreferenceStore {
    func string(forKey defaultName: String) -> String? { nil }
    func double(forKey defaultName: String) -> Double? { nil }
    func set(_ value: Any?, forKey defaultName: String) {}
}

enum SiloWellPalette: String, CaseIterable, Identifiable {
    case teal
    case iris
    case ember

    var id: String { rawValue }

    func name(locale: Locale) -> String {
        switch self {
        case .teal: SiloWellLocalization.text("palette.teal", locale: locale)
        case .iris: SiloWellLocalization.text("palette.iris", locale: locale)
        case .ember: SiloWellLocalization.text("palette.ember", locale: locale)
        }
    }
    var name: String { name(locale: Locale(identifier: "en")) }

    var primary: Color {
        switch self {
        case .teal: Color(hex: 0x0AB5BE)
        case .iris: Color(hex: 0x8065E9)
        case .ember: Color(hex: 0xDC7629)
        }
    }

    var secondary: Color {
        switch self {
        case .teal: Color(hex: 0x087F8C)
        case .iris: Color(hex: 0x5A48BB)
        case .ember: Color(hex: 0xA94E1C)
        }
    }
}

enum SiloWellAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    func name(locale: Locale) -> String {
        switch self {
        case .system: SiloWellLocalization.text("appearance.system", locale: locale)
        case .light: SiloWellLocalization.text("appearance.light", locale: locale)
        case .dark: SiloWellLocalization.text("appearance.dark", locale: locale)
        }
    }
    var name: String { name(locale: Locale(identifier: "ru")) }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Resolves the app's selected mode against an injected system appearance.
/// A nil AppKit appearance deliberately inherits from the containing window, so
/// System mode keeps following macOS appearance changes in both SwiftUI and AppKit.
struct SiloWellAppearanceStyle: Equatable {
    let colorScheme: ColorScheme
    let nativeAppearanceName: NSAppearance.Name?

    static func resolve(mode: SiloWellAppearanceMode, systemColorScheme: ColorScheme) -> Self {
        switch mode {
        case .system:
            Self(colorScheme: systemColorScheme, nativeAppearanceName: nil)
        case .light:
            Self(colorScheme: .light, nativeAppearanceName: .aqua)
        case .dark:
            Self(colorScheme: .dark, nativeAppearanceName: .darkAqua)
        }
    }
}

enum SiloWellMenuBackground: String, CaseIterable, Identifiable {
    case graphite
    case deepColor
    case nativeContrast
    case midnight

    var id: String { rawValue }

    func name(locale: Locale) -> String {
        switch self {
        case .graphite: SiloWellLocalization.text("background.graphite", locale: locale)
        case .deepColor: SiloWellLocalization.text("background.deepColor", locale: locale)
        case .nativeContrast: SiloWellLocalization.text("background.nativeContrast", locale: locale)
        case .midnight: SiloWellLocalization.text("background.midnight", locale: locale)
        }
    }
    var name: String { name(locale: Locale(identifier: "en")) }

    func colorScheme(matching appearance: ColorScheme, mode: SiloWellAppearanceMode = .system) -> ColorScheme {
        mode.colorScheme ?? appearance
    }

    func background(for scheme: ColorScheme, palette: SiloWellPalette) -> Color {
        switch self {
        case .graphite:
            Color(hex: scheme == .dark ? 0x22282C : 0xE5E8EA)
        case .deepColor:
            deepColor(for: palette, scheme: scheme, surface: false)
        case .nativeContrast:
            Color(nsColor: .underPageBackgroundColor)
        case .midnight:
            Color(hex: scheme == .dark ? 0x101214 : 0xC7CDD1)
        }
    }

    func surface(for scheme: ColorScheme, palette: SiloWellPalette) -> Color {
        switch self {
        case .graphite:
            Color(hex: scheme == .dark ? 0x30383D : 0xF8F9FA)
        case .deepColor:
            deepColor(for: palette, scheme: scheme, surface: true)
        case .nativeContrast:
            Color(nsColor: .controlBackgroundColor)
        case .midnight:
            Color(hex: scheme == .dark ? 0x1B1E20 : 0xE2E6E8)
        }
    }

    func border(for scheme: ColorScheme, palette: SiloWellPalette) -> Color {
        switch self {
        case .graphite:
            Color(hex: scheme == .dark ? 0x4D585E : 0xB7C0C5)
        case .deepColor:
            (scheme == .dark ? palette.primary : palette.secondary).opacity(0.55)
        case .nativeContrast:
            Color(nsColor: .separatorColor)
        case .midnight:
            Color(hex: scheme == .dark ? 0x3A3E41 : 0xA8B0B5)
        }
    }

    func accent(for scheme: ColorScheme, palette: SiloWellPalette) -> Color {
        scheme == .dark ? palette.primary : palette.secondary
    }

    private func deepColor(for palette: SiloWellPalette, scheme: ColorScheme, surface: Bool) -> Color {
        let hex: UInt32
        switch (palette, scheme, surface) {
        case (.teal, .dark, false): hex = 0x07383D
        case (.teal, .dark, true): hex = 0x10484E
        case (.iris, .dark, false): hex = 0x241B49
        case (.iris, .dark, true): hex = 0x32265C
        case (.ember, .dark, false): hex = 0x3D210F
        case (.ember, .dark, true): hex = 0x4D2D18
        case (.teal, .light, false): hex = 0xD8ECEE
        case (.teal, .light, true): hex = 0xF2F9FA
        case (.iris, .light, false): hex = 0xE5E0F5
        case (.iris, .light, true): hex = 0xF7F5FC
        case (.ember, .light, false): hex = 0xF2E2D5
        case (.ember, .light, true): hex = 0xFCF7F3
        @unknown default: hex = surface ? 0xF5F5F5 : 0xE5E5E5
        }
        return Color(hex: hex)
    }
}

enum SiloWellMenuMaterial: String, CaseIterable, Identifiable {
    case frostedGraphite
    case crystalGlass
    case smokedGlass

    var id: String { rawValue }

    func name(locale: Locale) -> String {
        switch self {
        case .frostedGraphite: SiloWellLocalization.text("material.frostedGraphite", locale: locale)
        case .crystalGlass: SiloWellLocalization.text("material.crystalGlass", locale: locale)
        case .smokedGlass: SiloWellLocalization.text("material.smokedGlass", locale: locale)
        }
    }
    var name: String { name(locale: Locale(identifier: "en")) }

    var visualEffectMaterial: NSVisualEffectView.Material {
        switch self {
        case .frostedGraphite: .popover
        case .crystalGlass: .underWindowBackground
        case .smokedGlass: .hudWindow
        }
    }

    func tint(for scheme: ColorScheme, palette: SiloWellPalette) -> Color {
        switch self {
        case .frostedGraphite:
            Color(hex: scheme == .dark ? 0x252B2F : 0xE2E7E9)
        case .crystalGlass:
            Color(hex: scheme == .dark ? 0xDDE8ED : 0xFFFFFF)
        case .smokedGlass:
            Color(hex: 0x101316)
        }
    }

    func border(for scheme: ColorScheme, increaseContrast: Bool) -> Color {
        let opacity = increaseContrast ? 0.72 : 0.38
        switch self {
        case .frostedGraphite: return Color.white.opacity(opacity)
        case .crystalGlass: return Color.white.opacity(increaseContrast ? 0.92 : 0.66)
        case .smokedGlass: return Color.white.opacity(increaseContrast ? 0.76 : 0.42)
        }
    }
}

@MainActor
final class AppearanceSettings: ObservableObject {
    static let paletteKey = "tactra.appearance.palette"
    static let modeKey = "tactra.appearance.mode"
    static let menuBackgroundKey = "tactra.appearance.menuBackground"
    static let menuMaterialKey = "tactra.appearance.menuMaterial"
    static let menuTransparencyKey = "tactra.appearance.menuTransparency"

    @Published var palette: SiloWellPalette {
        didSet {
            preferences.set(
                palette.rawValue,
                forKey: UserDefaultsMigration.activeKey(forLegacyKey: Self.paletteKey, bundleIdentifier: bundleIdentifier)
            )
        }
    }

    @Published var appearanceMode: SiloWellAppearanceMode {
        didSet {
            preferences.set(
                appearanceMode.rawValue,
                forKey: UserDefaultsMigration.activeKey(forLegacyKey: Self.modeKey, bundleIdentifier: bundleIdentifier)
            )
        }
    }

    @Published var menuBackground: SiloWellMenuBackground {
        didSet {
            preferences.set(
                menuBackground.rawValue,
                forKey: UserDefaultsMigration.activeKey(forLegacyKey: Self.menuBackgroundKey, bundleIdentifier: bundleIdentifier)
            )
        }
    }

    @Published var menuMaterial: SiloWellMenuMaterial {
        didSet {
            preferences.set(
                menuMaterial.rawValue,
                forKey: UserDefaultsMigration.activeKey(forLegacyKey: Self.menuMaterialKey, bundleIdentifier: bundleIdentifier)
            )
        }
    }

    /// Adjustable tint-layer transparency over the native AppKit visual effect.
    @Published var menuTransparency: Double {
        didSet {
            let boundedValue = min(max(menuTransparency, 0), Self.maximumMenuTransparency)
            if menuTransparency != boundedValue { menuTransparency = boundedValue }
            preferences.set(
                boundedValue,
                forKey: UserDefaultsMigration.activeKey(forLegacyKey: Self.menuTransparencyKey, bundleIdentifier: bundleIdentifier)
            )
        }
    }

    nonisolated static let maximumMenuTransparency = 100.0

    /// Tint opacity applied over the native blur. 0% is opaque; 100% leaves only a light tint.
    static func glassTintOpacity(for transparency: Double) -> Double {
        let fraction = min(max(transparency, 0), maximumMenuTransparency) / maximumMenuTransparency
        return 1 - fraction * 0.94
    }

    static func nativeGlassAllowed(reduceTransparency: Bool) -> Bool { !reduceTransparency }

    private let preferences: AppearancePreferenceStore
    private let bundleIdentifier: String?

    init(
        isIsolatedTest: Bool = CommandLine.arguments.contains(DownloadsRuntimeContext.testModeArgument),
        preferences: AppearancePreferenceStore? = nil,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        let store: AppearancePreferenceStore = isIsolatedTest
            ? IsolatedAppearancePreferenceStore()
            : (preferences ?? UserDefaults.standard)
        self.preferences = store
        self.bundleIdentifier = bundleIdentifier
        palette = SiloWellPalette(rawValue: store.string(forKey: Self.preferenceKey(Self.paletteKey, bundleIdentifier: bundleIdentifier)) ?? "") ?? .teal
        appearanceMode = SiloWellAppearanceMode(rawValue: store.string(forKey: Self.preferenceKey(Self.modeKey, bundleIdentifier: bundleIdentifier)) ?? "") ?? .system
        menuBackground = SiloWellMenuBackground(rawValue: store.string(forKey: Self.preferenceKey(Self.menuBackgroundKey, bundleIdentifier: bundleIdentifier)) ?? "") ?? .graphite
        menuMaterial = SiloWellMenuMaterial(rawValue: store.string(forKey: Self.preferenceKey(Self.menuMaterialKey, bundleIdentifier: bundleIdentifier)) ?? "") ?? .frostedGraphite
        let savedTransparency = store.double(forKey: Self.preferenceKey(Self.menuTransparencyKey, bundleIdentifier: bundleIdentifier))
        let usableTransparency = savedTransparency.flatMap { $0.isFinite ? $0 : nil } ?? 42
        menuTransparency = min(max(usableTransparency, 0), Self.maximumMenuTransparency)
    }

    private static func preferenceKey(_ key: String, bundleIdentifier: String?) -> String {
        UserDefaultsMigration.activeKey(forLegacyKey: key, bundleIdentifier: bundleIdentifier)
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
