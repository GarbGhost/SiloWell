import SwiftUI
import Foundation

struct ExistingDownload: Codable, Identifiable, Equatable {
    let name: String
    let file_id: String
    let sha256: String
    let size: Int64
    let mtime_ns: Int64
    let category: String
    let target_name: String
    let conflict: Bool
    let file_kind: String?
    var id: String { file_id + "/" + name }
    var destination: String { category + "/" + target_name }
}

private struct ExistingDownloadsResponse: Decodable { let files: [ExistingDownload] }

struct ExistingSortResult: Decodable {
    enum Outcome: String, Decodable { case moved, alreadySorted = "already_sorted", skipped = "skipped_manually_returned", error }
    let outcome: Outcome
    let message: String
}

@MainActor
final class ExistingDownloadsModel: ObservableObject {
    @Published private(set) var files: [ExistingDownload] = []
    @Published var selected = Set<String>()
    @Published private(set) var isBusy = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var isSorting = false
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var successes = Set<String>()
    @Published private(set) var alreadySorted = Set<String>()
    @Published private(set) var skipped = Set<String>()
    @Published private(set) var failures: [String: String] = [:]
    @Published private(set) var error: String?
    private let client: SortEngineClient
    private var needsRefreshAfterCurrent = false

    init(client: SortEngineClient) { self.client = client }

    var finished: Set<String> { successes.union(alreadySorted).union(skipped) }
    var canSort: Bool { !isBusy && files.contains { selected.contains($0.id) && !finished.contains($0.id) } }

    private func run(_ arguments: [String]) async throws -> (Data, Int32) {
        let client = client
        return try await Task.detached(priority: .utility) {
            let process = client.makeProcess(arguments: arguments)
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (data, process.terminationStatus)
        }.value
    }

    func refresh() async {
        if isBusy {
            needsRefreshAfterCurrent = true
            return
        }
        isBusy = true
        isRefreshing = true
        error = nil
        defer {
            isRefreshing = false
            isBusy = false
            if needsRefreshAfterCurrent {
                needsRefreshAfterCurrent = false
                Task { await self.refresh() }
            }
        }
        do {
            let (data, status) = try await run(["--existing-preview"])
            guard status == 0 else {
                error = String(decoding: data, as: UTF8.self)
                return
            }
            let updatedFiles = try JSONDecoder().decode(ExistingDownloadsResponse.self, from: data).files
            let validIDs = Set(updatedFiles.map(\.id))
            files = updatedFiles
            selected = selected.intersection(validIDs)
            successes = successes.intersection(validIDs)
            alreadySorted = alreadySorted.intersection(validIDs)
            skipped = skipped.intersection(validIDs)
            failures = failures.filter { validIDs.contains($0.key) }
            completed = 0
            total = 0
        } catch { self.error = error.localizedDescription }
    }

    func sortSelected() async {
        guard canSort else { return }
        // Freeze explicit consent before the first asynchronous operation.
        let batch = files.filter { selected.contains($0.id) && !finished.contains($0.id) }
        isBusy = true
        isSorting = true
        total = batch.count
        completed = 0
        defer {
            isSorting = false
            isBusy = false
            NotificationCenter.default.post(name: .existingDownloadsFinished, object: nil)
            if needsRefreshAfterCurrent {
                needsRefreshAfterCurrent = false
                Task { await self.refresh() }
            }
        }
        for file in batch {
            do {
                let token = String(decoding: try JSONEncoder().encode(file), as: UTF8.self)
                let (data, status) = try await run(["--existing-file", token])
                let result: ExistingSortResult
                do { result = try JSONDecoder().decode(ExistingSortResult.self, from: data) }
                catch {
                    let detail = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    throw NSError(domain: "SiloWell.SortResult", code: Int(status), userInfo: [
                        NSLocalizedDescriptionKey: detail.isEmpty ? SiloWellLocalization.text("existing.invalidResult") : detail
                    ])
                }
                switch (result.outcome, status) {
                case (.moved, 0), (.alreadySorted, 0), (.skipped, 1):
                    switch result.outcome {
                    case .moved:
                        successes.insert(file.id)
                        files.removeAll { $0.id == file.id }
                    case .alreadySorted:
                        alreadySorted.insert(file.id)
                        files.removeAll { $0.id == file.id }
                    case .skipped:
                        skipped.insert(file.id)
                    case .error: break
                    }
                    failures[file.id] = nil
                    selected.remove(file.id)
                default:
                    failures[file.id] = result.message.isEmpty
                        ? SiloWellLocalization.text("existing.invalidResult") : result.message
                }
            } catch { failures[file.id] = error.localizedDescription }
            completed += 1
        }
    }
}

extension Notification.Name {
    static let existingDownloadsFinished = Notification.Name("SiloWell.existingDownloadsFinished")
}

struct ExistingDownloadsView: View {
    let context: DownloadsRuntimeContext
    @StateObject private var model: ExistingDownloadsModel
    @ObservedObject private var watcher: SandboxWatcher
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    init(context: DownloadsRuntimeContext, watcher: SandboxWatcher) {
        self.context = context
        _model = StateObject(wrappedValue: ExistingDownloadsModel(client: SortEngineClient(context: context)))
        _watcher = ObservedObject(wrappedValue: watcher)
    }

    private func text(_ key: String) -> String { SiloWellLocalization.text("existing." + key, locale: locale) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(text("title"))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.primary)
                Text(text("explanation"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.secondary)
            }

            HStack(spacing: 8) {
                secondaryActionButton(text("selectAll")) {
                    model.selected = Set(model.files.filter { !model.finished.contains($0.id) }.map(\.id))
                }
                secondaryActionButton(text("selectNone")) {
                    model.selected.removeAll()
                }
                Spacer()
                EditorialRefreshButton(
                    size: 32,
                    isRefreshing: model.isRefreshing,
                    isDisabled: model.isBusy,
                    helpText: text("refresh")
                ) {
                    Task { await model.refresh() }
                }
            }
            .disabled(model.isBusy)

            ScrollView {
                LazyVStack(spacing: 8) {
                    if model.files.isEmpty && !model.isBusy {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(text("empty"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Color.primary)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .silowellGlassCard(cornerRadius: 12, interactive: false)
                    } else {
                        ForEach(model.files) { file in
                            fileRow(file)
                        }
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
            }

            if let error = model.error {
                Label(text("failure") + " " + error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .textSelection(.enabled)
            }
            if model.isBusy {
                HStack(spacing: 10) {
                    if model.total > 0 {
                        ProgressView(value: Double(model.completed), total: Double(model.total))
                            .frame(maxWidth: 260)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(text(model.total > 0 ? "sorting" : "loading"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.secondary)
                }
            }
            if model.total > 0 {
                Text(String(format: text("reportDetailed"), model.successes.count, model.alreadySorted.count, model.skipped.count, model.failures.count))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.secondary)
            }
            if let safetyKey = watcher.automaticSortingSafetyIssueKey {
                Label(SiloWellLocalization.text(safetyKey, locale: locale), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.orange)
            }

            HStack(spacing: 10) {
                secondaryActionButton(text("later")) { dismiss() }
                    .disabled(model.isBusy)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                primaryActionButton(text("sort"), isDisabled: !model.canSort || watcher.automaticSortingSafetyIssueKey != nil) {
                    Task { await model.sortSelected() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(minWidth: 680, minHeight: 420)
        .background(SiloWellGlassWindowBackdrop(material: .underWindowBackground).ignoresSafeArea())
        .tint(Color.accentColor)
        .task { await model.refresh() }
    }

    private func fileRow(_ file: ExistingDownload) -> some View {
        let isSelected = model.selected.contains(file.id)
        let isDisabled = model.isBusy || model.finished.contains(file.id)
        let iconURL = context.downloadsDirectory.appendingPathComponent(file.name)
        return HStack(alignment: .center, spacing: 12) {
            Button {
                if isSelected { model.selected.remove(file.id) }
                else if !isDisabled { model.selected.insert(file.id) }
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.75))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 5))
            .disabled(isDisabled)
            .accessibilityLabel(file.name)

            Image(nsImage: NSWorkspace.shared.icon(forFile: iconURL.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(file.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text("\(URL(fileURLWithPath: file.name).pathExtension.uppercased()) · \(SiloWellLocalization.bytes(file.size, locale: locale)) · → \(file.destination)")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if file.conflict {
                    Label(text("conflict"), systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
                if model.successes.contains(file.id) {
                    Label(text("success"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11)).foregroundStyle(.green)
                }
                if model.alreadySorted.contains(file.id) {
                    Label(text("alreadySorted"), systemImage: "checkmark.circle")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if model.skipped.contains(file.id) {
                    Label(text("skipped"), systemImage: "info.circle")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let reason = model.failures[file.id] {
                    Text(text("failure") + " " + SiloWellLocalization.message(reason, locale: locale))
                        .font(.system(size: 11)).foregroundStyle(Color(nsColor: .systemRed)).textSelection(.enabled)
                    Text(text("refreshRequired")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)

            Text(SiloWellLocalization.categoryName(for: file.category, locale: locale))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.9))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(isSelected ? 0.22 : 0.12), in: Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .silowellGlassCard(cornerRadius: 12, interactive: false, tint: isSelected ? Color.accentColor.opacity(0.10) : nil)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            guard !isDisabled else { return }
            if isSelected { model.selected.remove(file.id) }
            else { model.selected.insert(file.id) }
        }
    }

    private func secondaryActionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .silowellGlassCard(cornerRadius: 9, interactive: false)
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 9))
    }

    private func primaryActionButton(_ title: String, isDisabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                if !model.selected.isEmpty {
                    Text("· \(model.selected.count)")
                        .font(.system(size: 12.5, weight: .bold))
                        .monospacedDigit()
                }
                Image(systemName: "arrow.right")
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isDisabled ? Color.accentColor.opacity(0.45) : Color.accentColor.opacity(0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 9))
        .disabled(isDisabled)
    }
}

struct ExistingDownloadsOffer: ViewModifier {
    @ObservedObject var watcher: SandboxWatcher
    @Environment(\.locale) private var locale
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.alert(SiloWellLocalization.text("existing.title", locale: locale), isPresented: $watcher.showExistingDownloadsOffer) {
            Button(SiloWellLocalization.text("existing.open", locale: locale)) { openWindow(id: "existing-downloads") }
            Button(SiloWellLocalization.text("existing.later", locale: locale), role: .cancel) {}
        } message: {
            Text(SiloWellLocalization.text("existing.offer", locale: locale))
        }
    }
}

struct OptionalExistingDownloadsOffer: ViewModifier {
    let watcher: SandboxWatcher?
    func body(content: Content) -> some View {
        if let watcher { content.modifier(ExistingDownloadsOffer(watcher: watcher)) }
        else { content }
    }
}
