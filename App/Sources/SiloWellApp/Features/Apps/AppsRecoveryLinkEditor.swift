import SwiftUI

struct AppsRecoveryLinkEditor: View {
    @Environment(\.locale) private var locale
    @State private var text: String
    @State private var error: String?
    let application: String
    let onSave: (String?) -> String?
    let onClose: () -> Void

    init(application: String, current: String?, onSave: @escaping (String?) -> String?, onClose: @escaping () -> Void) {
        self.application = application; self.onSave = onSave; self.onClose = onClose
        _text = State(initialValue: current ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(SiloWellLocalization.text("apps.userSource.edit", locale: locale)).font(.headline)
            Text(application).font(.subheadline).textSelection(.enabled)
            TextField("https://…", text: $text)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(SiloWellLocalization.text("apps.userSource.edit", locale: locale))
                .onChange(of: text) { _ in error = nil }
            Text(SiloWellLocalization.text("apps.userSource.notice", locale: locale))
                .font(.caption).foregroundStyle(.secondary)
            Text(SiloWellLocalization.text("apps.userSource.session", locale: locale))
                .font(.caption).foregroundStyle(.secondary)
            if let error {
                Text(SiloWellLocalization.text(error, locale: locale)).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button(SiloWellLocalization.text("apps.userSource.delete", locale: locale)) { commit(nil) }
                Spacer()
                Button(SiloWellLocalization.text("apps.userSource.cancel", locale: locale), action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button(SiloWellLocalization.text("apps.userSource.save", locale: locale)) { commit(text) }
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 450)
    }

    private func commit(_ value: String?) {
        if let value, let reason = AppsRecoveryLinkSession.errorKey(for: value) { error = reason; return }
        error = onSave(value)
        if error == nil { onClose() }
    }
}
