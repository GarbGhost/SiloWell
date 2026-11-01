import SwiftUI

struct AppearanceSettingsView: View {
    @EnvironmentObject private var settings: AppearanceSettings
    @EnvironmentObject private var languageSettings: LanguageSettings
    @Environment(\.locale) private var locale

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                settingsSection("Язык интерфейса") {
                    labeledPicker("Язык интерфейса", selection: $languageSettings.language) {
                        Text("Системный").tag(InterfaceLanguage.system)
                        Text("Русский").tag(InterfaceLanguage.russian)
                        Text("English").tag(InterfaceLanguage.english)
                    }
                }

                settingsSection(SiloWellLocalization.text("appearance.palette", locale: locale)) {
                    Picker(SiloWellLocalization.text("appearance.palette", locale: locale), selection: $settings.palette) {
                        ForEach(SiloWellPalette.allCases) { palette in
                            HStack(spacing: 8) {
                                Circle().fill(palette.primary).frame(width: 11, height: 11)
                                Circle().fill(palette.secondary).frame(width: 11, height: 11)
                                Text(palette.name(locale: locale))
                            }
                            .tag(palette)
                        }
                    }
                    .pickerStyle(.radioGroup)
                }

                settingsSection(SiloWellLocalization.text("appearance.title", locale: locale)) {
                    labeledPicker(SiloWellLocalization.text("appearance.mode", locale: locale), selection: $settings.appearanceMode) {
                        ForEach(SiloWellAppearanceMode.allCases) { mode in
                            Text(mode.name(locale: locale)).tag(mode)
                        }
                    }
                    labeledPicker(SiloWellLocalization.text("appearance.background", locale: locale), selection: $settings.menuBackground) {
                        ForEach(SiloWellMenuBackground.allCases) { background in
                            Text(background.name(locale: locale)).tag(background)
                        }
                    }
                    labeledPicker(SiloWellLocalization.text("appearance.material", locale: locale), selection: $settings.menuMaterial) {
                        ForEach(SiloWellMenuMaterial.allCases) { material in
                            Text(material.name(locale: locale)).tag(material)
                        }
                    }
                    transparencyControl
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Color.clear)
        .navigationTitle(SiloWellLocalization.text("appearance.title", locale: locale))
    }

    private func settingsSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
            VStack(alignment: .leading, spacing: 12, content: content)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 4)
    }

    private func labeledPicker<Selection: Hashable, Content: View>(
        _ title: String,
        selection: Binding<Selection>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker(title, selection: selection, content: content)
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var transparencyControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(SiloWellLocalization.text("appearance.glassTransparency", locale: locale))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text("\(Int(settings.menuTransparency.rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $settings.menuTransparency, in: 0...AppearanceSettings.maximumMenuTransparency)
                .accessibilityLabel(SiloWellLocalization.text("appearance.glassTransparency", locale: locale))
                .accessibilityHint(SiloWellLocalization.text("appearance.glassHint", locale: locale))
            HStack(spacing: 8) {
                Text(SiloWellLocalization.text("appearance.glassOpaque", locale: locale))
                Spacer(minLength: 4)
                Text(SiloWellLocalization.text("appearance.glassTransparent", locale: locale))
                    .multilineTextAlignment(.trailing)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
