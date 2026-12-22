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

/// Where usage comes from. Built-in is the default; CodexBar stays available as a fallback.
enum AIUsageSource: String, CaseIterable, Defaults.Serializable, Identifiable {
    case builtIn
    case codexBar

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .builtIn: return "Built-in"
        case .codexBar: return "CodexBar"
        }
    }
}

extension Defaults.Keys {
    static let aiControlCenterEnabled = Key<Bool>("aiControlCenterEnabled", default: true)
    static let aiProviderCodexEnabled = Key<Bool>("aiProviderCodexEnabled", default: true)
    static let aiProviderClaudeEnabled = Key<Bool>("aiProviderClaudeEnabled", default: true)
    static let aiProviderAntigravityEnabled = Key<Bool>("aiProviderAntigravityEnabled", default: true)
    static let aiRefreshInterval = Key<AIRefreshInterval>("aiRefreshInterval", default: .fifteen)
    /// The user agreed that their sign-ins on this Mac may be read to fetch usage — by the built-in
    /// source or by CodexBar (REQUIREMENTS §6). Until then nothing is fetched. (Key name kept so an
    /// existing consent stays valid.)
    static let aiCodexBarConsent = Key<Bool>("aiCodexBarConsent", default: false)
    /// Optional CodexBarCLI path; empty = standard install locations. The helper verifies the signature.
    static let aiCodexBarPath = Key<String>("aiCodexBarPath", default: "")
    static let aiUsageSource = Key<AIUsageSource>("aiUsageSource", default: .builtIn)
    /// Consent for the built-in source, where this app's helper itself reads the sign-ins. Separate
    /// from `aiCodexBarConsent`, which was given for CodexBar (review round 12, P1-1).
    static let aiBuiltInConsent = Key<Bool>("aiBuiltInConsent", default: false)
}

extension AIUsageSource {
    /// The consent that applies to this source.
    var consentKey: Defaults.Key<Bool> {
        switch self {
        case .builtIn: return .aiBuiltInConsent
        case .codexBar: return .aiCodexBarConsent
        }
    }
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
        appliedSource = Self.sourceSignature
        manager = AIUsageManager(
            source: Self.makeSource(),
            enabledProviders: Self.enabledProvidersFromDefaults()
        )
        manager.fetchingAllowed = Self.consentGiven
    }

    /// Consent for the currently selected source.
    static var consentGiven: Bool { Defaults[Defaults[.aiUsageSource].consentKey] }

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

        // Source and consent are applied together in applyEnabledState (review round 13).
        Defaults.publisher(keys: .aiCodexBarPath, .aiUsageSource, .aiCodexBarConsent, .aiBuiltInConsent, options: [])
            .sink { [weak self] _ in Task { @MainActor in self?.applyEnabledState() } }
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

    /// The source settings the manager's source was made from.
    private var appliedSource: String
    private static var sourceSignature: String { "\(Defaults[.aiUsageSource].rawValue)|\(Defaults[.aiCodexBarPath])" }

    /// Changes the source and its consent in one synchronous step, so the manager never holds one
    /// source together with the other source's consent.
    private func applySource() {
        if appliedSource != Self.sourceSignature {
            appliedSource = Self.sourceSignature
            manager.fetchingAllowed = false
            manager.setSource(Self.makeSource())
        }
        manager.fetchingAllowed = Self.consentGiven
    }

    private func applyEnabledState() {
        applySource()
        if Defaults[.aiControlCenterEnabled] && Self.consentGiven {
            manager.startAutoRefresh(interval: Defaults[.aiRefreshInterval].duration)
        } else {
            manager.shutdown()
            // Keep the selected tab consistent with what is shown: the AI tab disappears, so do not
            // leave `currentView` on `.ai` (ContentView would show Home with no tab selected).
            // Not when only consent is missing: the AI tab stays and shows the consent card.
            if !Defaults[.aiControlCenterEnabled], BoringViewCoordinator.shared.currentView == .ai {
                BoringViewCoordinator.shared.currentView = .home
            }
        }
    }

    private static func enabledProvidersFromDefaults() -> [AIProvider] {
        AIProvider.allCases.filter { Defaults[$0.enabledKey] }
    }

    private static func makeSource() -> QuotaProvider {
        // Real usage only. Sample data (FixtureQuotaProvider) is for previews and tests.
        switch Defaults[.aiUsageSource] {
        case .builtIn:
            return HelperQuotaProvider(backend: .builtIn)
        case .codexBar:
            let path = Defaults[.aiCodexBarPath].trimmingCharacters(in: .whitespacesAndNewlines)
            return HelperQuotaProvider(backend: .codexBar(executablePath: path.isEmpty ? nil : path))
        }
    }
}
