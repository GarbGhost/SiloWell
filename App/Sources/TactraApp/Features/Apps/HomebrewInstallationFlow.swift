import Foundation
import Combine

enum HomebrewInstallFailure: Equatable, Sendable {
    case unavailable
    case network
    case permissions
    case exitCode(Int32)
    case timedOut
    case cancelled
}

enum HomebrewInstallOutcome: Equatable, Sendable {
    case completed
    case failed(HomebrewInstallFailure)
}

enum HomebrewWorkflowState: Equatable {
    case checking
    case missing
    case installed(version: String, path: String)
    case broken(HomebrewInstallFailure?)
    case installing(progress: Double)

    var checkResult: HomebrewCheckResult {
        switch self {
        case .checking, .installing: .checking
        case .missing: .missing
        case let .installed(version, path): .installed(version: version, path: path)
        case .broken: .broken
        }
    }
}

@MainActor
protocol HomebrewInstallationBackend: AnyObject {
    func install(progress: @escaping @MainActor (Double) -> Void) async -> HomebrewInstallOutcome
    func cancel()
}

/// Real installation remains intentionally unavailable until a separate security review.
@MainActor
final class UnavailableHomebrewInstallationBackend: HomebrewInstallationBackend {
    func install(progress: @escaping @MainActor (Double) -> Void) async -> HomebrewInstallOutcome {
        .failed(.unavailable)
    }
    func cancel() {}
}

enum SyntheticHomebrewInstallScenario: String, CaseIterable, Identifiable {
    case success, networkError, permissionsError, exitError, timeout
    var id: String { rawValue }
}

/// In-memory only: no process, network, or filesystem access.
@MainActor
final class SyntheticHomebrewInstallationBackend: HomebrewInstallationBackend {
    var scenario: SyntheticHomebrewInstallScenario = .success
    private(set) var checkResult: HomebrewCheckResult = .installed(version: "4.5.0", path: "/synthetic/homebrew/bin/brew")
    private var cancelled = false

    func setCheckResult(_ result: HomebrewCheckResult) { checkResult = result }
    func check() async -> HomebrewCheckResult { checkResult }

    func install(progress: @escaping @MainActor (Double) -> Void) async -> HomebrewInstallOutcome {
        cancelled = false
        let selected = scenario
        let steps = selected == .timeout ? 8 : 5
        for step in 1...steps {
            if cancelled || Task.isCancelled { return .failed(.cancelled) }
            progress(Double(step) / Double(steps))
            do { try await Task.sleep(nanoseconds: selected == .timeout ? 50_000_000 : 400_000_000) }
            catch { return .failed(.cancelled) }
        }
        if cancelled || Task.isCancelled { return .failed(.cancelled) }
        switch selected {
        case .success:
            checkResult = .installed(version: "4.5.0", path: "/synthetic/homebrew/bin/brew")
            return .completed
        case .networkError: return .failed(.network)
        case .permissionsError: return .failed(.permissions)
        case .exitError: return .failed(.exitCode(17))
        case .timeout: return .failed(.timedOut)
        }
    }

    func cancel() { cancelled = true }
}

/// Serializes checks and installation, rejects stale check results, and only reports
/// success after the injected read-only checker confirms Homebrew is actually ready.
@MainActor
final class HomebrewInstallationCoordinator: ObservableObject {
    @Published private(set) var state: HomebrewWorkflowState = .checking
    @Published private(set) var isBusy = false

    private let checker: @MainActor () async -> HomebrewCheckResult
    private let backend: any HomebrewInstallationBackend
    private var generation = 0
    private var task: Task<Void, Never>?

    init(backend: any HomebrewInstallationBackend,
         checker: @escaping @MainActor () async -> HomebrewCheckResult = {
             let checker = HomebrewInstallationChecker()
             return await Task.detached(priority: .utility) { checker.check() }.value
         }) {
        self.backend = backend
        self.checker = checker
    }

    func setSyntheticState(_ result: HomebrewCheckResult) {
        guard !isBusy else { return }
        generation += 1
        state = Self.workflowState(for: result)
    }

    func refresh() {
        guard !isBusy else { return }
        generation += 1
        let token = generation
        isBusy = true
        state = .checking
        task = Task { [weak self] in
            guard let self else { return }
            let result = await checker()
            guard generation == token, !Task.isCancelled else { return }
            state = Self.workflowState(for: result)
            isBusy = false
            task = nil
        }
    }

    func installConfirmed(_ confirmed: Bool) {
        guard confirmed, !isBusy, state == .missing else { return }
        generation += 1
        let token = generation
        isBusy = true
        state = .installing(progress: 0)
        task = Task { [weak self] in
            guard let self else { return }
            let outcome = await backend.install { [weak self] progress in
                guard let self, generation == token else { return }
                state = .installing(progress: min(1, max(0, progress)))
            }
            guard generation == token, !Task.isCancelled else { return }
            switch outcome {
            case .completed:
                // A fake installer cannot manufacture a green result.
                state = .checking
                let checked = await checker()
                guard generation == token, !Task.isCancelled else { return }
                state = Self.workflowState(for: checked)
            case let .failed(reason):
                state = reason == .cancelled ? .missing : .broken(reason)
            }
            isBusy = false
            task = nil
        }
    }

    func cancelInstallation() {
        guard case .installing = state else { return }
        generation += 1
        task?.cancel()
        task = nil
        backend.cancel()
        isBusy = false
        state = .missing
    }

    func prepareRetryAfterInstallFailure() {
        guard case let .broken(reason) = state, let reason, reason != .unavailable else { return }
        state = .missing
    }

    func cancelPendingWork() {
        guard isBusy else { return }
        generation += 1
        task?.cancel()
        task = nil
        backend.cancel()
        isBusy = false
        if case .installing = state { state = .missing }
    }

    private static func workflowState(for result: HomebrewCheckResult) -> HomebrewWorkflowState {
        switch result {
        case .checking: .checking
        case .missing: .missing
        case let .installed(version, path): .installed(version: version, path: path)
        case .broken: .broken(nil)
        }
    }
}

enum HomebrewPlatformSupport {
    case supported
    case warning(String)

    static func assessment(majorVersion: Int, isAppleSilicon: Bool) -> Self {
        if majorVersion < 13 { return .warning("apps.homebrew.platform.unsupported") }
        if isAppleSilicon && majorVersion < 15 { return .warning("apps.homebrew.platform.warning") }
        if !isAppleSilicon { return .warning("apps.homebrew.platform.warning") }
        return .supported
    }

    static var current: Self {
        var system = utsname()
        uname(&system)
        let capacity = MemoryLayout.size(ofValue: system.machine)
        var machineField = system.machine
        let machine = withUnsafePointer(to: &machineField) {
            $0.withMemoryRebound(to: CChar.self, capacity: capacity) {
                String(cString: $0)
            }
        }
        return assessment(majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                          isAppleSilicon: machine == "arm64")
    }
}
