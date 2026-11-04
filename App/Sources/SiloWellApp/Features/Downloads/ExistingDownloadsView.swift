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
    var id: String { file_id + "/" + name }
    var destination: String { category + "/" + target_name }
}

private struct ExistingDownloadsResponse: Decodable { let files: [ExistingDownload] }

@MainActor
final class ExistingDownloadsModel: ObservableObject {
    @Published private(set) var files: [ExistingDownload] = []
    @Published var selected = Set<String>()
    @Published private(set) var isBusy = false
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var successes = Set<String>()
    @Published private(set) var failures: [String: String] = [:]
    @Published private(set) var error: String?
    private let client: SortEngineClient

    init(client: SortEngineClient) { self.client = client }

    var canSort: Bool { !isBusy && files.contains { selected.contains($0.id) && !successes.contains($0.id) } }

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
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        selected.removeAll()
        files = []
        successes = []
        failures = [:]
        completed = 0
        total = 0
        error = nil
        do {
            let (data, status) = try await run(["--existing-preview"])
            guard status == 0 else {
                error = String(decoding: data, as: UTF8.self)
                return
            }
            files = try JSONDecoder().decode(ExistingDownloadsResponse.self, from: data).files
        } catch { self.error = error.localizedDescription }
    }

    func sortSelected() async {
        guard canSort else { return }
        // Freeze explicit consent before the first asynchronous operation.
        let batch = files.filter { selected.contains($0.id) && !successes.contains($0.id) }
        isBusy = true
        total = batch.count
        completed = 0
        defer {
            isBusy = false
            NotificationCenter.default.post(name: .existingDownloadsFinished, object: nil)
        }
        for file in batch {
            do {
                let token = String(decoding: try JSONEncoder().encode(file), as: UTF8.self)
                let (data, status) = try await run(["--existing-file", token])
                if status == 0 {
                    successes.insert(file.id)
                    failures[file.id] = nil
                    selected.remove(file.id)
                } else {
                    failures[file.id] = String(decoding: data, as: UTF8.self)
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
            Text(text("title")).font(.title2.bold())
            Text(text("explanation")).foregroundStyle(.secondary)
            HStack {
                Button(text("selectAll")) { model.selected = Set(model.files.filter { !model.successes.contains($0.id) }.map(\.id)) }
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
                    .disabled(model.isBusy || model.successes.contains(file.id))
                    .accessibilityLabel(file.name)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(file.name).fontWeight(.medium).textSelection(.enabled)
                        Text("\(URL(fileURLWithPath: file.name).pathExtension.uppercased()) · \(SiloWellLocalization.bytes(file.size, locale: locale)) · \(SiloWellLocalization.categoryName(for: file.category, locale: locale))")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("→ \(file.destination)").font(.caption).textSelection(.enabled)
                        if file.conflict { Label(text("conflict"), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                        if model.successes.contains(file.id) { Label(text("success"), systemImage: "checkmark.circle").foregroundStyle(.green) }
                        if let reason = model.failures[file.id] {
                            Text(text("failure") + " " + SiloWellLocalization.message(reason, locale: locale))
                                .font(.caption).foregroundStyle(.red).textSelection(.enabled)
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
                Text(String(format: text("report"), model.successes.count, model.failures.count)).font(.callout)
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
        .frame(minWidth: 650, minHeight: 480)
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
