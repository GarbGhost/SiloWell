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
    @StateObject private var model: ExistingDownloadsModel
    @ObservedObject private var watcher: SandboxWatcher
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    init(context: DownloadsRuntimeContext, watcher: SandboxWatcher) {
        _model = StateObject(wrappedValue: ExistingDownloadsModel(client: SortEngineClient(context: context)))
        _watcher = ObservedObject(wrappedValue: watcher)
    }

    private func text(_ key: String) -> String { SiloWellLocalization.text("existing." + key, locale: locale) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(text("explanation")).foregroundStyle(.secondary)
            HStack {
                Button(text("selectAll")) { model.selected = Set(model.files.filter { !model.finished.contains($0.id) }.map(\.id)) }
                Button(text("selectNone")) { model.selected.removeAll() }
                Spacer()
                Button(text("refresh")) { Task { await model.refresh() } }
            }.disabled(model.isBusy)
            List(model.files) { file in
                HStack(alignment: .top, spacing: 12) {
                    Toggle(file.name, isOn: Binding(
                        get: { model.selected.contains(file.id) },
                        set: { if $0 { model.selected.insert(file.id) } else { model.selected.remove(file.id) } }
                    ))
                    .labelsHidden()
                    .disabled(model.isBusy || model.finished.contains(file.id))
                    .accessibilityLabel(file.name)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(file.name).fontWeight(.medium).textSelection(.enabled)
                        Text("\(URL(fileURLWithPath: file.name).pathExtension.uppercased()) · \(SiloWellLocalization.bytes(file.size, locale: locale)) · \(SiloWellLocalization.categoryName(for: file.category, locale: locale))")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("→ \(file.destination)").font(.caption).textSelection(.enabled)
                        if file.conflict { Label(text("conflict"), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                        if model.successes.contains(file.id) { Label(text("success"), systemImage: "checkmark.circle").foregroundStyle(.green) }
                        if model.alreadySorted.contains(file.id) { Label(text("alreadySorted"), systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                        if model.skipped.contains(file.id) { Label(text("skipped"), systemImage: "info.circle").foregroundStyle(.secondary) }
                        if let reason = model.failures[file.id] {
                            Text(text("failure") + " " + SiloWellLocalization.message(reason, locale: locale))
                                .font(.caption).foregroundStyle(.red).textSelection(.enabled)
                            Text(text("refreshRequired")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }.padding(.vertical, 5)
            }
            if model.files.isEmpty && !model.isBusy { Text(text("empty")).foregroundStyle(.secondary) }
            if let error = model.error { Text(text("failure") + " " + error).foregroundStyle(.red).textSelection(.enabled) }
            if model.isBusy {
                if model.total > 0 { ProgressView(value: Double(model.completed), total: Double(model.total)) }
                else { ProgressView().controlSize(.small) }
                Text(text(model.total > 0 ? "sorting" : "loading")).font(.caption)
            }
            if model.total > 0 {
                Text(String(format: text("reportDetailed"), model.successes.count, model.alreadySorted.count, model.skipped.count, model.failures.count)).font(.callout)
            }
            if watcher.automaticSortingSafetyIssueKey != nil {
                Text(SiloWellLocalization.text(watcher.automaticSortingSafetyIssueKey!, locale: locale)).foregroundStyle(.orange)
            }
            HStack {
                Button(text("later")) { dismiss() }.disabled(model.isBusy).keyboardShortcut(.cancelAction)
                Spacer()
                Button(text("sort")) { Task { await model.sortSelected() } }
                    .disabled(!model.canSort || watcher.automaticSortingSafetyIssueKey != nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 650, minHeight: 300)
        .task { await model.refresh() }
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
