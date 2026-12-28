import AppKit
import SwiftUI

struct AppearanceSettingsView: View {
    var runtimeContext: DownloadsRuntimeContext? = nil
    var watcher: SandboxWatcher? = nil
    @EnvironmentObject private var languageSettings: LanguageSettings
    @EnvironmentObject private var loginItemSettings: LoginItemSettingsModel
    @Environment(\.locale) private var locale

    @State private var notificationsEnabled = false
    @State private var clearConfirmPresented = false
    @State private var isClearingHistory = false
    @State private var historyStatusMessage: String?
    @State private var historyStatusIsError = false

    @State private var updateState: UpdateCheckState = .idle

    private let gitHubRepoURL = URL(string: "https://github.com/GarbGhost/SiloWell")!
    private let gitHubLatestReleaseAPI = URL(string: "https://api.github.com/repos/GarbGhost/SiloWell/releases/latest")!

    private var t: (String) -> String { { SiloWellLocalization.text($0, locale: locale) } }

    private var selectedLanguage: Binding<InterfaceLanguage> {
        Binding(
            get: { languageSettings.language.resolvedLanguage },
            set: { languageSettings.language = $0 }
        )
    }

    private var versionLabel: String {
        AppVersionMetadata.displayText(from: Bundle.main.infoDictionary ?? [:]) ?? "v1.0"
    }

    private var currentShortVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0.0.0"
    }

    var body: some View {
        SiloWellThinScrollView(dynamicTrailingGutter: 18) {
            VStack(alignment: .leading, spacing: 9) {
                generalCard
                    .zIndex(10)
                notificationsCard
                    .zIndex(1)
                historyCard
                    .zIndex(1)
                aboutAndUpdatesCard
                    .zIndex(1)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: 680, alignment: .topLeading)
            .padding(.top, 2)
            .padding(.bottom, 16)
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.clear)
        .navigationTitle("")
        .onAppear {
            loginItemSettings.refresh()
            if runtimeContext?.isIsolatedTest != true {
                notificationsEnabled = UserDefaults.standard.bool(forKey: SortNotifications.defaultsKey)
            }
        }
        .alert(t("settings.history.confirmTitle"), isPresented: $clearConfirmPresented) {
            Button(t("settings.history.confirmCancel"), role: .cancel) {}
            Button(t("settings.history.clear"), role: .destructive) {
                Task { await clearHistory() }
            }
        } message: {
            Text(t("settings.history.confirmMessage"))
        }
    }

    private var generalCard: some View {
        settingsCard(titleKey: "settings.section.general", symbol: "slider.horizontal.3", tint: DownloadsEditorialPalette.cobalt) {
            HStack(alignment: .center, spacing: 16) {
                Text(t("language.title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)
                Spacer(minLength: 12)
                EditorialNativeMenuButton(
                    title: selectedLanguage.wrappedValue.displayName(locale: locale),
                    options: InterfaceLanguage.selectableLanguages.map { language in
                        EditorialNativeMenuOption(
                            id: language.rawValue,
                            title: language.displayName(locale: locale),
                            isSelected: selectedLanguage.wrappedValue == language
                        )
                    },
                    height: 32,
                    alignMenuTrailing: true
                ) { chosenID in
                    if let language = InterfaceLanguage(rawValue: chosenID) {
                        selectedLanguage.wrappedValue = language
                    }
                }
                .accessibilityLabel(t("language.title"))
                .accessibilityValue(selectedLanguage.wrappedValue.displayName(locale: locale))
                .accessibilityIdentifier("settings.language")
            }
            .zIndex(10)

            rowDivider

            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(t("login.title"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)

                    Text(loginItemSettings.localizedStatusMessage(locale: locale))
                        .font(.system(size: 11.5))
                        .foregroundStyle(loginItemSettings.status == .requiresApproval ? Color.orange : DownloadsEditorialPalette.muted)

                    if let error = loginItemSettings.localizedErrorMessage(locale: locale) {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(DownloadsEditorialPalette.coral)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                Toggle(t("login.title"), isOn: Binding(
                    get: { loginItemSettings.isEnabled },
                    set: { loginItemSettings.setEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(SettingsHoverSwitchStyle())
                .disabled(!loginItemSettings.isAvailable)
                .accessibilityIdentifier("settings.loginItem")
            }

            if let watcher {
                rowDivider
                AutoSortSettingsRow(watcher: watcher, locale: locale)
            }
        }
    }

    private var notificationsCard: some View {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        return settingsCard(titleKey: "settings.section.notifications", symbol: "bell.fill", tint: DownloadsEditorialPalette.coral) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("settings.notifications.toggle"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                    Text(
                        notificationsEnabled
                            ? (isRussian ? "Системные уведомления включены" : "System notifications are on")
                            : (isRussian ? "Системные уведомления выключены" : "System notifications are off")
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
                }
                Spacer(minLength: 12)
                Toggle(t("settings.notifications.toggle"), isOn: Binding(
                    get: { notificationsEnabled },
                    set: { newValue in
                        notificationsEnabled = newValue
                        if runtimeContext?.isIsolatedTest != true {
                            UserDefaults.standard.set(newValue, forKey: SortNotifications.defaultsKey)
                            if newValue {
                                SortNotifications.requestPermissionIfNeeded(isTestMode: false)
                            }
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(SettingsHoverSwitchStyle())
                .accessibilityIdentifier("settings.notifications")
            }
        }
    }

    private var historyCard: some View {
        settingsCard(titleKey: "settings.section.history", symbol: "clock.arrow.circlepath", tint: Color(red: 0.85, green: 0.47, blue: 0.02)) {
            VStack(alignment: .leading, spacing: 10) {
                Text(t("settings.history.description"))
                    .font(.system(size: 12))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    Button {
                        clearConfirmPresented = true
                    } label: {
                        HStack(spacing: 7) {
                            if isClearingHistory {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "trash")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(t("settings.history.clear"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(DownloadsEditorialPalette.coral)
                        .padding(.horizontal, 13)
                        .frame(height: 34)
                        .background(DownloadsEditorialPalette.coral.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DownloadsEditorialPalette.coral.opacity(0.32), lineWidth: 0.9))
                    }
                    .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
                    .disabled(isClearingHistory || runtimeContext == nil)
                    .accessibilityIdentifier("settings.history.clear")

                    if let historyStatusMessage {
                        Text(historyStatusMessage)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(historyStatusIsError ? DownloadsEditorialPalette.coral : Color(red: 0.12, green: 0.56, blue: 0.25))
                            .lineLimit(2)
                    }
                }
            }
        }
    }

    private var aboutAndUpdatesCard: some View {
        settingsCard(titleKey: "settings.section.about", symbol: "arrow.triangle.2.circlepath.circle.fill", tint: DownloadsEditorialPalette.cobalt) {
            HStack(alignment: .center, spacing: 12) {
                Text(t("settings.about.version"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)
                Spacer()
                Text(versionLabel)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(DownloadsEditorialPalette.rule.opacity(0.22), in: Capsule())
            }

            rowDivider

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        Task { await checkForUpdates() }
                    } label: {
                        HStack(spacing: 7) {
                            if case .checking = updateState {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(t("settings.about.checkUpdates"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 13)
                        .frame(height: 34)
                        .background(DownloadsEditorialPalette.cobalt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
                    .disabled(isUpdateBusy)
                    .accessibilityIdentifier("settings.updates.check")

                    Button {
                        NSWorkspace.shared.open(gitHubRepoURL)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "link")
                                .font(.system(size: 12, weight: .semibold))
                            Text(t("settings.about.openGitHub"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.primary)
                        .padding(.horizontal, 13)
                        .frame(height: 34)
                        .silowellGlassCard(cornerRadius: 9, interactive: false)
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 9))
                    .accessibilityIdentifier("settings.about.github")
                }

                updateStatusView
            }
        }
    }

    private var isUpdateBusy: Bool {
        switch updateState {
        case .checking, .downloading:
            return true
        case .idle, .upToDate, .available, .downloaded, .failed:
            return false
        }
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updateState {
        case .idle:
            EmptyView()
                .frame(height: 20)
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(t("settings.about.checking"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
                    .lineLimit(1)
            }
            .frame(height: 20, alignment: .leading)
        case .upToDate:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.22, green: 0.80, blue: 0.42))
                Text(t("settings.about.upToDate"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.94))
                    .lineLimit(1)
            }
            .frame(height: 20, alignment: .leading)
        case let .available(tag, releaseURL, dmgURL, dmgName, notes):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.cobalt)
                    Text(String(format: t("settings.about.available"), locale: locale, tag))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                    Spacer(minLength: 0)
                }

                if let notes, !notes.isEmpty {
                    Text(notes)
                        .font(.system(size: 12))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .lineSpacing(3)
                }

                HStack(spacing: 10) {
                    Button {
                        if let dmgURL {
                            Task { await downloadAndOpenDMG(url: dmgURL, suggestedName: dmgName ?? "SiloWell-\(tag).dmg") }
                        } else {
                            NSWorkspace.shared.open(releaseURL)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: dmgURL != nil ? "arrow.down.circle.fill" : "arrow.up.right.square")
                                .font(.system(size: 12, weight: .semibold))
                            Text(dmgURL != nil ? t("settings.about.download") : t("settings.about.openRelease"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(DownloadsEditorialPalette.cobalt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
                    .accessibilityIdentifier("settings.updates.download")

                    if dmgURL != nil {
                        Button {
                            NSWorkspace.shared.open(releaseURL)
                        } label: {
                            Text(t("settings.about.openRelease"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(DownloadsEditorialPalette.cobalt)
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                        }
                        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DownloadsEditorialPalette.cobalt.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(DownloadsEditorialPalette.cobalt.opacity(0.28), lineWidth: 0.9)
            )
            .padding(.top, 2)
        case let .downloading(name):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(String(format: t("settings.about.downloading"), locale: locale, name))
                    .font(.system(size: 11.5))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(height: 20, alignment: .leading)
        case let .downloaded(fileURL):
            HStack(spacing: 8) {
                Label(String(format: t("settings.about.downloaded"), locale: locale, fileURL.lastPathComponent), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(red: 0.12, green: 0.56, blue: 0.25))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                } label: {
                    Text(t("settings.about.revealInFinder"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.cobalt)
                        .underline()
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 5))
            }
            .frame(height: 20, alignment: .leading)
        case let .failed(message):
            Label(message ?? t("settings.about.checkFailed"), systemImage: "exclamationmark.triangle")
                .font(.system(size: 11.5))
                .foregroundStyle(DownloadsEditorialPalette.coral)
                .lineLimit(1)
                .frame(height: 20, alignment: .leading)
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(DownloadsEditorialPalette.rule.opacity(0.45))
            .frame(height: 0.8)
    }

    private func settingsCard<Content: View>(
        titleKey: String,
        symbol: String,
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 22, height: 22)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(t(titleKey))
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)
            }
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .silowellGlassCard(cornerRadius: 15, interactive: false)
    }

    @MainActor
    private func clearHistory() async {
        guard let context = runtimeContext else {
            historyStatusIsError = true
            historyStatusMessage = t("settings.history.unavailable")
            return
        }
        isClearingHistory = true
        historyStatusMessage = nil
        defer { isClearingHistory = false }

        do {
            let result = try await Task.detached(priority: .userInitiated) { () -> (Int32, String) in
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = [
                    "python3", "-B",
                    context.sorterScript.path,
                    "--clear-history",
                    "--downloads-dir", context.downloadsDirectory.path,
                    "--data-dir", context.dataDirectory.path
                ]
                var env = ProcessInfo.processInfo.environment
                env["PYTHONDONTWRITEBYTECODE"] = "1"
                process.environment = env
                process.standardOutput = pipe
                process.standardError = pipe
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            }.value

            if result.0 == 0 {
                historyStatusIsError = false
                historyStatusMessage = t("settings.history.cleared")
            } else {
                historyStatusIsError = true
                historyStatusMessage = String(format: t("settings.history.failed"), locale: locale, result.1.isEmpty ? "exit \(result.0)" : result.1)
            }
        } catch {
            historyStatusIsError = true
            historyStatusMessage = String(format: t("settings.history.failed"), locale: locale, error.localizedDescription)
        }
    }

    @MainActor
    private func checkForUpdates() async {
        updateState = .checking
        var request = URLRequest(url: gitHubLatestReleaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("SiloWell/\(currentShortVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tagName = json["tag_name"] as? String else {
                updateState = .failed(nil)
                return
            }
            let normalizedTag = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
            let remoteVersion = normalizedTag.hasPrefix("v") ? String(normalizedTag.dropFirst()) : normalizedTag
            let htmlURL = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? gitHubRepoURL
            let dmgAsset = Self.selectDMGAsset(from: json["assets"] as? [[String: Any]])
            let releaseNotes = Self.summarizeReleaseNotes(json["body"] as? String)
            if Self.isNewer(remote: remoteVersion, than: currentShortVersion) {
                updateState = .available(
                    tag: normalizedTag,
                    releaseURL: htmlURL,
                    dmgURL: dmgAsset?.url,
                    dmgName: dmgAsset?.name,
                    notes: releaseNotes
                )
            } else {
                updateState = .upToDate
            }
        } catch {
            updateState = .failed(nil)
        }
    }

    @MainActor
    private func downloadAndOpenDMG(url: URL, suggestedName: String) async {
        updateState = .downloading(suggestedName)
        var request = URLRequest(url: url)
        request.setValue("SiloWell/\(currentShortVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 120

        do {
            let (tempURL, response) = try await URLSession.shared.download(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                updateState = .failed(t("settings.about.downloadFailed"))
                return
            }

            let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
            let destinationURL = Self.uniqueDestinationURL(in: downloadsDir, preferredName: suggestedName)
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
            updateState = .downloaded(destinationURL)
            NSWorkspace.shared.open(destinationURL)
        } catch {
            updateState = .failed(t("settings.about.downloadFailed"))
        }
    }

    private static func selectDMGAsset(from assets: [[String: Any]]?) -> (name: String, url: URL)? {
        guard let assets else { return nil }
        let dmgAssets: [(name: String, url: URL)] = assets.compactMap { asset in
            guard let name = asset["name"] as? String,
                  name.lowercased().hasSuffix(".dmg"),
                  let urlString = asset["browser_download_url"] as? String,
                  let url = URL(string: urlString) else {
                return nil
            }
            return (name: name, url: url)
        }
        return dmgAssets.first(where: { $0.name.lowercased().contains("arm64") }) ?? dmgAssets.first
    }

    private static func uniqueDestinationURL(in directory: URL, preferredName: String) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(preferredName)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        let base = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var index = 2
        while index < 1000 {
            let nextName = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            let nextURL = directory.appendingPathComponent(nextName)
            if !fm.fileExists(atPath: nextURL.path) {
                return nextURL
            }
            index += 1
        }
        return directory.appendingPathComponent("\(UUID().uuidString)-\(preferredName)")
    }

    private static func summarizeReleaseNotes(_ rawBody: String?) -> String? {
        guard let rawBody else { return nil }
        var inCodeBlock = false
        var lines: [String] = []
        for rawLine in rawBody.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }
            if inCodeBlock || trimmed.isEmpty { continue }
            if trimmed.hasPrefix("## ") { continue }
            if trimmed.hasPrefix("### ") {
                let heading = trimmed.dropFirst(4).lowercased()
                if heading.contains("установка") || heading.contains("целостности") || heading.contains("install") || heading.contains("sha-256") {
                    break
                }
                continue
            }
            var cleaned = trimmed
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
            if cleaned.hasPrefix("- ") {
                cleaned = "• " + cleaned.dropFirst(2)
            }
            if cleaned.hasPrefix("*Примечание:") || cleaned.hasPrefix("*Note:") {
                continue
            }
            lines.append(cleaned)
            if lines.count >= 5 { break }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func isNewer(remote: String, than current: String) -> Bool {
        let r = remote.split(separator: ".").compactMap { Int($0) }
        let c = current.split(separator: ".").compactMap { Int($0) }
        let count = max(r.count, c.count)
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let cv = i < c.count ? c[i] : 0
            if rv != cv { return rv > cv }
        }
        return false
    }
}

private enum UpdateCheckState: Equatable {
    case idle
    case checking
    case upToDate
    case available(tag: String, releaseURL: URL, dmgURL: URL?, dmgName: String?, notes: String?)
    case downloading(String)
    case downloaded(URL)
    case failed(String?)
}

private struct AutoSortSettingsRow: View {
    @ObservedObject var watcher: SandboxWatcher
    let locale: Locale

    var body: some View {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        let isDisabled = watcher.automaticSortingSafetyIssueKey != nil
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SiloWellLocalization.text("downloads.preview.automaticSorting", locale: locale))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)

                Text(
                    isDisabled
                        ? (isRussian ? "Недоступно: проверьте безопасность папки загрузок" : "Unavailable: check downloads folder safety")
                        : (watcher.automaticSortingEnabled
                            ? (isRussian ? "Новые завершённые загрузки сортируются автоматически" : "New completed downloads are sorted automatically")
                            : (isRussian ? "Автоматическая сортировка выключена" : "Automatic sorting is off"))
                )
                .font(.system(size: 11.5))
                .foregroundStyle(DownloadsEditorialPalette.muted)
            }
            Spacer(minLength: 12)
            Toggle(SiloWellLocalization.text("downloads.preview.automaticSorting", locale: locale), isOn: Binding(
                get: { watcher.automaticSortingEnabled },
                set: { enabled in
                    guard !enabled || watcher.automaticSortingSafetyIssueKey == nil else { return }
                    watcher.automaticSortingEnabled = enabled
                    if enabled { watcher.start() } else { watcher.stop() }
                }
            ))
            .labelsHidden()
            .toggleStyle(SettingsHoverSwitchStyle())
            .disabled(isDisabled)
            .accessibilityIdentifier("settings.automaticSorting")
        }
    }
}

struct SettingsHoverSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsHoverSwitchBody(configuration: configuration)
    }
}

private struct SettingsHoverSwitchBody: View {
    let configuration: ToggleStyle.Configuration
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            guard isEnabled else { return }
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Color.accentColor : Color.primary.opacity(0.22))
                    .frame(width: 40, height: 22)
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isHovered ? Color.white.opacity(0.68) : Color.white.opacity(0.20),
                                lineWidth: isHovered ? 1.1 : 0.7
                            )
                    )
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .shadow(color: Color.black.opacity(0.20), radius: 1.5, x: 0, y: 1)
                    .padding(2)
            }
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.72), value: configuration.isOn)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
            .opacity(isEnabled ? 1 : 0.5)
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 11))
        .onHover { isHovered = $0 }
    }
}
