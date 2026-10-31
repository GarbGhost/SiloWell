import XCTest
import SwiftUI
import AppKit
@testable import TactraApp

@MainActor
final class AppearanceSettingsTests: XCTestCase {
    func testPaletteAndAppearanceDefaults() {
        let store = MemoryAppearancePreferenceStore()
        let settings = AppearanceSettings(isIsolatedTest: false, preferences: store)

        XCTAssertEqual(settings.palette, .teal)
        XCTAssertEqual(settings.appearanceMode, .system)
        XCTAssertEqual(settings.menuBackground, .graphite)
        XCTAssertEqual(settings.menuMaterial, .frostedGraphite)
        XCTAssertEqual(settings.menuTransparency, 42)
        XCTAssertNil(settings.appearanceMode.colorScheme)
        XCTAssertEqual(TactraPalette.allCases.map(\.name), ["Teal", "Iris", "Ember"])
        XCTAssertEqual(TactraMenuBackground.allCases.map(\.name), ["Graphite", "Deep Color", "Native Contrast", "Midnight"])
        XCTAssertEqual(TactraMenuMaterial.allCases.map(\.name), ["Frosted Graphite", "Crystal Glass", "Smoked Glass"])
    }

    func testPaletteAndAppearanceChangesArePersistedAndRestored() {
        let store = MemoryAppearancePreferenceStore()
        let settings = AppearanceSettings(isIsolatedTest: false, preferences: store)
        settings.palette = .iris
        settings.appearanceMode = .dark
        settings.menuBackground = .deepColor
        settings.menuMaterial = .crystalGlass
        settings.menuTransparency = 48

        let restored = AppearanceSettings(isIsolatedTest: false, preferences: store)
        XCTAssertEqual(restored.palette, .iris)
        XCTAssertEqual(restored.appearanceMode, .dark)
        XCTAssertEqual(restored.menuBackground, .deepColor)
        XCTAssertEqual(restored.menuMaterial, .crystalGlass)
        XCTAssertEqual(restored.menuTransparency, 48)
        XCTAssertEqual(restored.appearanceMode.colorScheme, .dark)
    }

    func testIsolatedModeDoesNotReadOrWritePreferenceStore() {
        let store = MemoryAppearancePreferenceStore(values: [
            AppearanceSettings.paletteKey: TactraPalette.ember.rawValue,
            AppearanceSettings.modeKey: TactraAppearanceMode.light.rawValue,
            AppearanceSettings.menuBackgroundKey: TactraMenuBackground.midnight.rawValue,
            AppearanceSettings.menuMaterialKey: TactraMenuMaterial.smokedGlass.rawValue,
            AppearanceSettings.menuTransparencyKey: 52.0
        ])
        let settings = AppearanceSettings(isIsolatedTest: true, preferences: store)
        settings.palette = .iris
        settings.appearanceMode = .dark
        settings.menuBackground = .graphite
        settings.menuMaterial = .crystalGlass
        settings.menuTransparency = 65

        XCTAssertEqual(settings.palette, .iris)
        XCTAssertEqual(settings.appearanceMode, .dark)
        XCTAssertEqual(settings.menuBackground, .graphite)
        XCTAssertEqual(settings.menuMaterial, .crystalGlass)
        XCTAssertEqual(settings.menuTransparency, 65)
        XCTAssertEqual(store.readCount, 0)
        XCTAssertEqual(store.writeCount, 0)
        XCTAssertEqual(store.values[AppearanceSettings.paletteKey] as? String, "ember")
        XCTAssertEqual(store.values[AppearanceSettings.modeKey] as? String, "light")
        XCTAssertEqual(store.values[AppearanceSettings.menuBackgroundKey] as? String, "midnight")
        XCTAssertEqual(store.values[AppearanceSettings.menuMaterialKey] as? String, "smokedGlass")
        XCTAssertEqual(store.values[AppearanceSettings.menuTransparencyKey] as? Double, 52)
    }

    func testThreeMenuMaterialsUseDistinctNativeEffectsAndRespondImmediately() {
        let store = MemoryAppearancePreferenceStore()
        let settings = AppearanceSettings(isIsolatedTest: false, preferences: store)
        let expectedEffects: [TactraMenuMaterial: NSVisualEffectView.Material] = [
            .frostedGraphite: .popover,
            .crystalGlass: .underWindowBackground,
            .smokedGlass: .hudWindow
        ]

        for material in TactraMenuMaterial.allCases {
            settings.menuMaterial = material
            XCTAssertEqual(settings.menuMaterial, material)
            XCTAssertEqual(settings.menuMaterial.visualEffectMaterial, expectedEffects[material])
            XCTAssertNotEqual(material.tint(for: .dark, palette: .teal).rgbHex, 0)
        }

        XCTAssertEqual(Set(TactraMenuMaterial.allCases.map(\.visualEffectMaterial)).count, 3)

        settings.menuTransparency = 65
        XCTAssertEqual(settings.menuTransparency, 65)
        XCTAssertEqual(store.values[AppearanceSettings.menuMaterialKey] as? String, "smokedGlass")
        XCTAssertEqual(store.values[AppearanceSettings.menuTransparencyKey] as? Double, 65)
    }

    func testMenuTransparencyIsBoundedToReadableRange() {
        let settings = AppearanceSettings(isIsolatedTest: false, preferences: MemoryAppearancePreferenceStore())
        settings.menuTransparency = 100
        XCTAssertEqual(settings.menuTransparency, AppearanceSettings.maximumMenuTransparency)
        settings.menuTransparency = -10
        XCTAssertEqual(settings.menuTransparency, 0)
    }

    func testMenuBackgroundsStayDistinctAndFollowAppearance() {
        let palette = TactraPalette.teal
        let lightBackgrounds = TactraMenuBackground.allCases.map { $0.background(for: .light, palette: palette) }
        let darkBackgrounds = TactraMenuBackground.allCases.map { $0.background(for: .dark, palette: palette) }
        XCTAssertEqual(Set(lightBackgrounds.map(\.rgbHex)).count, TactraMenuBackground.allCases.count)
        XCTAssertEqual(Set(darkBackgrounds.map(\.rgbHex)).count, TactraMenuBackground.allCases.count)

        XCTAssertEqual(TactraMenuBackground.midnight.colorScheme(matching: .light), .light)
        XCTAssertEqual(TactraMenuBackground.graphite.colorScheme(matching: .light), .light)
        XCTAssertEqual(TactraMenuBackground.graphite.colorScheme(matching: .dark), .dark)
        XCTAssertEqual(TactraMenuBackground.midnight.background(for: .light, palette: palette).rgbHex, 0xC7CDD1)
    }

    func testCompactMenuAppearanceModeOverridesInheritedSystemScheme() {
        XCTAssertEqual(TactraMenuBackground.graphite.colorScheme(matching: .dark, mode: .light), .light)
        XCTAssertEqual(TactraMenuBackground.deepColor.colorScheme(matching: .light, mode: .dark), .dark)
        XCTAssertEqual(TactraMenuBackground.graphite.colorScheme(matching: .light, mode: .system), .light)
        XCTAssertEqual(TactraMenuBackground.midnight.colorScheme(matching: .light, mode: .light), .light)
    }

    func testDeepColorBackgroundTracksEveryPaletteWithDistinctSurfaces() {
        for palette in TactraPalette.allCases {
            let light = TactraMenuBackground.deepColor.background(for: .light, palette: palette)
            let lightSurface = TactraMenuBackground.deepColor.surface(for: .light, palette: palette)
            let dark = TactraMenuBackground.deepColor.background(for: .dark, palette: palette)
            let darkSurface = TactraMenuBackground.deepColor.surface(for: .dark, palette: palette)

            XCTAssertNotEqual(light.rgbHex, dark.rgbHex)
            XCTAssertNotEqual(lightSurface.rgbHex, darkSurface.rgbHex)
            XCTAssertNotEqual(light.rgbHex, lightSurface.rgbHex)
            XCTAssertNotEqual(dark.rgbHex, darkSurface.rgbHex)
        }
    }

    func testPalettesExposeRequestedPrimaryAndSecondaryColors() {
        XCTAssertEqual(TactraPalette.teal.primary.rgbHex, 0x0AB5BE)
        XCTAssertEqual(TactraPalette.teal.secondary.rgbHex, 0x087F8C)
        XCTAssertEqual(TactraPalette.iris.primary.rgbHex, 0x8065E9)
        XCTAssertEqual(TactraPalette.iris.secondary.rgbHex, 0x5A48BB)
        XCTAssertEqual(TactraPalette.ember.primary.rgbHex, 0xDC7629)
        XCTAssertEqual(TactraPalette.ember.secondary.rgbHex, 0xA94E1C)
    }

    func testTransparencySliderHasMonotonicVisibleEffectAndAccessibilityFallback() {
        let opaque = AppearanceSettings.glassTintOpacity(for: 0)
        let middle = AppearanceSettings.glassTintOpacity(for: 50)
        let maximum = AppearanceSettings.glassTintOpacity(for: 100)
        XCTAssertEqual(opaque, 1, accuracy: 0.001)
        XCTAssertEqual(middle, 0.53, accuracy: 0.001)
        XCTAssertEqual(maximum, 0.06, accuracy: 0.001)
        XCTAssertGreaterThan(opaque, middle)
        XCTAssertGreaterThan(middle, maximum)
        XCTAssertEqual(AppearanceSettings.glassTintOpacity(for: -1), opaque)
        XCTAssertEqual(AppearanceSettings.glassTintOpacity(for: 110), maximum)
        XCTAssertTrue(AppearanceSettings.nativeGlassAllowed(reduceTransparency: false))
        XCTAssertFalse(AppearanceSettings.nativeGlassAllowed(reduceTransparency: true))
    }

    func testSystemAppearanceFollowsInjectedLightDarkChangesForBothSurfaces() {
        // The same resolved style is passed into the main window and popover.
        let initial = TactraAppearanceStyle.resolve(mode: .system, systemColorScheme: .dark)
        XCTAssertEqual(initial.colorScheme, .dark)
        XCTAssertNil(initial.nativeAppearanceName)

        let changed = TactraAppearanceStyle.resolve(mode: .system, systemColorScheme: .light)
        XCTAssertEqual(changed.colorScheme, .light)
        XCTAssertNil(changed.nativeAppearanceName)
        XCTAssertNotEqual(initial.colorScheme, changed.colorScheme)
    }

    func testExplicitAppearanceOverridesSystemAndMapsToNativeAppearance() {
        let systemLight = TactraAppearanceStyle.resolve(mode: .light, systemColorScheme: .dark)
        XCTAssertEqual(systemLight.colorScheme, .light)
        XCTAssertEqual(systemLight.nativeAppearanceName, .aqua)

        let systemDark = TactraAppearanceStyle.resolve(mode: .dark, systemColorScheme: .light)
        XCTAssertEqual(systemDark.colorScheme, .dark)
        XCTAssertEqual(systemDark.nativeAppearanceName, .darkAqua)
    }

    func testExplicitLightModeTakesPrecedenceOverMidnightBackgroundScheme() {
        XCTAssertEqual(TactraMenuBackground.midnight.colorScheme(matching: .dark, mode: .light), .light)
        XCTAssertEqual(TactraMenuBackground.midnight.background(for: .light, palette: .teal).rgbHex, 0xC7CDD1)
        XCTAssertEqual(TactraMenuBackground.midnight.surface(for: .light, palette: .teal).rgbHex, 0xE2E6E8)
        XCTAssertNotEqual(
            TactraMenuBackground.midnight.background(for: .light, palette: .teal).rgbHex,
            TactraMenuBackground.midnight.background(for: .dark, palette: .teal).rgbHex
        )
        XCTAssertEqual(TactraMenuBackground.midnight.colorScheme(matching: .light, mode: .system), .light)
        XCTAssertEqual(TactraMenuBackground.midnight.colorScheme(matching: .dark, mode: .system), .dark)
        XCTAssertEqual(TactraMenuBackground.graphite.colorScheme(matching: .dark, mode: .system), .dark)
    }

    func testHistoryFilenameLayoutUsesThreeLinesBeforeEllipsis() {
        XCTAssertEqual(SortHistoryFilenameLayout.maximumLines, 3)
    }

    func testMainWindowBackdropPolicyKeepsWindowClearAndNonOpaque() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        TactraMainWindowPolicy.configure(window)
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .clear)
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.titlebarAppearsTransparent)
    }
}

private final class MemoryAppearancePreferenceStore: AppearancePreferenceStore {
    var values: [String: Any]
    private(set) var readCount = 0
    private(set) var writeCount = 0

    init(values: [String: Any] = [:]) { self.values = values }

    func string(forKey defaultName: String) -> String? {
        readCount += 1
        return values[defaultName] as? String
    }

    func double(forKey defaultName: String) -> Double? {
        readCount += 1
        return values[defaultName] as? Double
    }

    func set(_ value: Any?, forKey defaultName: String) {
        writeCount += 1
        values[defaultName] = value
    }
}

private extension Color {
    var rgbHex: UInt32 {
        let resolved = NSColor(self).usingColorSpace(.deviceRGB)!
        return UInt32(resolved.redComponent * 255 + 0.5) << 16
            | UInt32(resolved.greenComponent * 255 + 0.5) << 8
            | UInt32(resolved.blueComponent * 255 + 0.5)
    }


}
