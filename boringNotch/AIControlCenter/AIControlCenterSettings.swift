//
//  AIControlCenterSettings.swift
//  boringNotch – AI Control Center
//
//  Settings keys (stored via the app's existing `Defaults` package) and the app-side
//  controller that wires settings into `AIUsageManager`.
//

import AppKit
import Combine
import Defaults
import Foundation

enum AIRefreshInterval: Int, CaseIterable, Defaults.Serializable, Identifiable {
    case five = 5
    case ten = 10
    case fifteen = 15
    case thirty = 30

    var id: Int { rawValue }
    var duration: Duration { .seconds(rawValue * 60) }
    var displayName: String { "\(rawValue) min" }
}

/// Which data source feeds the AI page.
enum AIDataSource: String, CaseIterable, Defaults.Serializable {
    /// Real usage through the CodexBar CLI (run by the XPC helper). Default.
    case codexBar
    /// Synthetic values for previews and UI checks; always labelled SAMPLE DATA.
    case fixture

    var displayName: String {
        switch self {
        case .codexBar: return "CodexBar (real usage)"
        case .fixture: return "Sample data"
        }
    }
}

extension FixtureScenario: Defaults.Serializable {}

extension Defaults.Keys {
    static let aiControlCenterEnabled = Key<Bool>("aiControlCenterEnabled", default: true)
    static let aiProviderCodexEnabled = Key<Bool>("aiProviderCodexEnabled", default: true)
    static let aiProviderClaudeEnabled = Key<Bool>("aiProviderClaudeEnabled", default: true)
    static let aiProviderAntigravityEnabled = Key<Bool>("aiProviderAntigravityEnabled", default: true)
    static let aiRefreshInterval = Key<AIRefreshInterval>("aiRefreshInterval", default: .fifteen)
    static let aiDataSource = Key<AIDataSource>("aiDataSource", default: .codexBar)
    /// Optional CodexBarCLI path; empty = standard install locations. The helper verifies the signature.
    static let aiCodexBarPath = Key<String>("aiCodexBarPath", default: "")
    static let aiFixtureScenario = Key<FixtureScenario>("aiFixtureScenario", default: .normal)
}

extension AIProvider {
    var enabledKey: Defaults.Key<Bool> {
        switch self {
        case .codex: return .aiProviderCodexEnabled
        case .claude: return .aiProviderClaudeEnabled
        case .antigravity: return .aiProviderAntigravityEnabled
        }
    }
}

/// App-side glue: owns the shared `AIUsageManager` and keeps it in sync with settings.
@MainActor
final class AIControlCenterController {
    static let shared = AIControlCenterController()

    let manager: AIUsageManager
    private var cancellables: Set<AnyCancellable> = []
    private var started = false

    private init() {
        manager = AIUsageManager(
            source: Self.makeSource(),
            enabledProviders: Self.enabledProvidersFromDefaults()
        )
    }

    /// Called once at app launch. Safe to call repeatedly.
    func start() {
        guard !started else { return }
        started = true

        Defaults.publisher(.aiControlCenterEnabled, options: [])
            .sink { [weak self] _ in Task { @MainActor in self?.applyEnabledState() } }
            .store(in: &cancellables)

        Defaults.publisher(keys: .aiProviderCodexEnabled, .aiProviderClaudeEnabled, .aiProviderAntigravityEnabled, options: [])
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.manager.setEnabledProviders(Self.enabledProvidersFromDefaults())
                    if Defaults[.aiControlCenterEnabled] { self.manager.refresh() }
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(keys: .aiDataSource, .aiFixtureScenario, .aiCodexBarPath, options: [])
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.manager.setSource(Self.makeSource())
                    if Defaults[.aiControlCenterEnabled] { self.manager.refresh() }
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.aiRefreshInterval, options: [])
            .sink { [weak self] _ in Task { @MainActor in self?.applyEnabledState() } }
            .store(in: &cancellables)

        // Rule 11 (docs/PHASE2_DESIGN.md): pause around sleep; resume 10 s after wake.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.wakeTask?.cancel()
                    self?.manager.shutdown()
                }
            }
            .store(in: &cancellables)
        workspace.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.wakeTask?.cancel()
                    self.wakeTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(10))
                        guard !Task.isCancelled else { return }
                        self?.applyEnabledState()
                    }
                }
            }
            .store(in: &cancellables)

        applyEnabledState()
    }

    private var wakeTask: Task<Void, Never>?

    func stop() {
        manager.shutdown()
    }

    private func applyEnabledState() {
        if Defaults[.aiControlCenterEnabled] {
            manager.startAutoRefresh(interval: Defaults[.aiRefreshInterval].duration)
        } else {
            manager.shutdown()
            // Keep the selected tab consistent with what is shown: the AI tab disappears, so do not
            // leave `currentView` on `.ai` (ContentView would show Home with no tab selected).
            if BoringViewCoordinator.shared.currentView == .ai {
                BoringViewCoordinator.shared.currentView = .home
            }
        }
    }

    private static func enabledProvidersFromDefaults() -> [AIProvider] {
        AIProvider.allCases.filter { Defaults[$0.enabledKey] }
    }

    private static func makeSource() -> QuotaProvider {
        switch Defaults[.aiDataSource] {
        case .codexBar:
            let path = Defaults[.aiCodexBarPath].trimmingCharacters(in: .whitespacesAndNewlines)
            return CodexBarQuotaProvider(executablePath: path.isEmpty ? nil : path)
        case .fixture:
            return FixtureQuotaProvider(scenario: Defaults[.aiFixtureScenario])
        }
    }
}
