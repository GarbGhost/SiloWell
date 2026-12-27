import SwiftUI

struct AppsRecoveryLinkEditor: View {
    @Environment(\.locale) private var locale
    @State private var text: String
    @State private var error: String?
    let application: String
    let hasSavedLink: Bool
    let onSave: (String?) -> String?
    let onClose: () -> Void

    private var isRussian: Bool {
        locale.language.languageCode?.identifier == "ru"
    }

    init(application: String, current: String?, onSave: @escaping (String?) -> String?, onClose: @escaping () -> Void) {
        self.application = application
        self.hasSavedLink = (current != nil && !current!.isEmpty)
        self.onSave = onSave
        self.onClose = onClose
        _text = State(initialValue: current ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "link.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(SiloWellLocalization.text("apps.userSource.edit", locale: locale))
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                    Text(application)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                        .textSelection(.enabled)
                }
                Spacer()
            }

            TextField("https://…", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(DownloadsEditorialPalette.ink)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(error == nil ? Color.white.opacity(0.22) : DownloadsEditorialPalette.coral.opacity(0.8), lineWidth: 1)
                )
                .accessibilityLabel(SiloWellLocalization.text("apps.userSource.edit", locale: locale))
                .onChange(of: text) { _ in error = nil }

            VStack(alignment: .leading, spacing: 4) {
                Text(SiloWellLocalization.text("apps.userSource.notice", locale: locale))
                    .font(.system(size: 11.5))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(isRussian
                     ? "Ссылка сохраняется локально на этом Mac и автоматически попадает в ZIP-копию."
                     : "The link is saved locally on this Mac and automatically included in ZIP backups.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DownloadsEditorialPalette.muted.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error {
                Label(SiloWellLocalization.text(error, locale: locale), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(DownloadsEditorialPalette.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    commit(nil)
                } label: {
                    Text(SiloWellLocalization.text("apps.userSource.delete", locale: locale))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(hasSavedLink ? DownloadsEditorialPalette.coral : DownloadsEditorialPalette.muted.opacity(0.55))
                        .padding(.horizontal, 13)
                        .frame(height: 32)
                        .background(
                            hasSavedLink ? DownloadsEditorialPalette.coral.opacity(0.12) : Color.white.opacity(0.05),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    hasSavedLink ? DownloadsEditorialPalette.coral.opacity(0.32) : Color.white.opacity(0.12),
                                    lineWidth: 0.75
                                )
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 16))
                .disabled(!hasSavedLink)

                Spacer()

                Button(action: onClose) {
                    Text(SiloWellLocalization.text("apps.userSource.cancel", locale: locale))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                        .contentShape(Capsule())
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 16))
                .keyboardShortcut(.cancelAction)

                Button {
                    commit(text)
                } label: {
                    Text(SiloWellLocalization.text("apps.userSource.save", locale: locale))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .frame(height: 32)
                        .background(DownloadsEditorialPalette.cobalt, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
                        .contentShape(Capsule())
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 16))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(
            ZStack {
                SiloWellGlassWindowBackdrop(material: .hudWindow)
                Color.black.opacity(0.16)
            }
        )
    }

    private func commit(_ value: String?) {
        if let value, let reason = AppsRecoveryLinkSession.errorKey(for: value) {
            error = reason
            return
        }
        error = onSave(value)
        if error == nil { onClose() }
    }
}
