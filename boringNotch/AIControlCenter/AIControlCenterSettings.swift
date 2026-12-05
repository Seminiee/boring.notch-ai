//
//  AIControlCenterSettings.swift
//  boringNotch – AI Control Center
//
//  Settings keys (stored via the app's existing `Defaults` package) and the app-side
//  controller that wires settings into `AIUsageManager`.
//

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
/// Phase 1 ships only `.fixture`. The CodexBar CLI source is added in Phase 2 after review.
enum AIDataSource: String, CaseIterable, Defaults.Serializable {
    case fixture

    var displayName: String {
        switch self {
        case .fixture: return "Sample data (fixture)"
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
    static let aiDataSource = Key<AIDataSource>("aiDataSource", default: .fixture)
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

        Defaults.publisher(keys: .aiDataSource, .aiFixtureScenario, options: [])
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

        applyEnabledState()
    }

    func stop() {
        manager.shutdown()
    }

    private func applyEnabledState() {
        if Defaults[.aiControlCenterEnabled] {
            manager.startAutoRefresh(interval: Defaults[.aiRefreshInterval].duration)
        } else {
            manager.shutdown()
        }
    }

    private static func enabledProvidersFromDefaults() -> [AIProvider] {
        AIProvider.allCases.filter { Defaults[$0.enabledKey] }
    }

    private static func makeSource() -> QuotaProvider {
        switch Defaults[.aiDataSource] {
        case .fixture:
            return FixtureQuotaProvider(scenario: Defaults[.aiFixtureScenario])
        }
    }
}

/// Lets in-notch buttons open a specific settings pane. `SettingsView` observes `requestedTab`;
/// @Published replays the current value on subscribe, so a request made before the settings
/// window exists is still honoured.
@MainActor
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    @Published var requestedTab: String?
    private init() {}
}
