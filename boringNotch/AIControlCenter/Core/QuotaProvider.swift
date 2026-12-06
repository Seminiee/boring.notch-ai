//
//  QuotaProvider.swift
//  boringNotch – AI Control Center
//

import Foundation

/// A source of usage data. Implementations: `FixtureQuotaProvider` (Phase 1),
/// CodexBar CLI adapter (Phase 2).
protocol QuotaProvider: Sendable {
    /// `true` when values are synthetic. The UI must label them as such.
    var isFixture: Bool { get }

    /// Fetches the current usage for one provider. Must honour task cancellation.
    func fetchUsage(for provider: AIProvider) async throws -> UsageSnapshot

    /// Stops work already handed to an external process (e.g. CodexBar runs in the XPC helper).
    /// Called when the manager abandons in-flight fetches. Default: nothing to stop.
    func cancelAll()
}

extension QuotaProvider {
    func cancelAll() {}
}

/// Synthetic scenarios used for previews and Phase 1 UI review. NEVER real data.
enum FixtureScenario: String, CaseIterable, Sendable {
    /// All three providers return plausible values.
    case normal
    /// Codex ok, Claude needs login, CodexBar missing for Antigravity – demonstrates partial failure.
    case mixedStates
    /// 0%, 100%, N/A and past reset times – demonstrates edge rendering.
    case edgeValues

    var displayName: String {
        switch self {
        case .normal: return "Normal"
        case .mixedStates: return "Partial failure"
        case .edgeValues: return "Edge values"
        }
    }
}

struct FixtureQuotaProvider: QuotaProvider {
    let scenario: FixtureScenario
    /// Simulated latency so loading states are visible.
    var latency: Duration = .milliseconds(450)
    /// Injected clock for deterministic tests.
    var now: @Sendable () -> Date = { Date() }

    var isFixture: Bool { true }

    func fetchUsage(for provider: AIProvider) async throws -> UsageSnapshot {
        if latency > .zero {
            try await Task.sleep(for: latency)
        }
        try Task.checkCancellation()
        let date = now()
        switch scenario {
        case .normal:
            return Self.normalSnapshot(for: provider, now: date)
        case .mixedStates:
            switch provider {
            case .codex: return Self.normalSnapshot(for: .codex, now: date)
            case .claude: throw QuotaFetchError.authRequired("Fixture: sign-in required")
            case .antigravity: throw QuotaFetchError.cliNotInstalled
            }
        case .edgeValues:
            return Self.edgeSnapshot(for: provider, now: date)
        }
    }

    static func normalSnapshot(for provider: AIProvider, now: Date) -> UsageSnapshot {
        func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
        let windows: [QuotaWindow]
        let plan: String?
        switch provider {
        case .codex:
            plan = "Plus"
            windows = [
                QuotaWindow(id: "primary", label: "Session", remainingFraction: 0.72, resetAt: at(134), durationSeconds: 18_000),
                QuotaWindow(id: "secondary", label: "Weekly", remainingFraction: 0.43, resetAt: at(60 * 24 * 3 + 200), durationSeconds: 604_800),
            ]
        case .claude:
            plan = nil
            windows = [
                QuotaWindow(id: "primary", label: "Session", remainingFraction: 0.18, resetAt: at(48), durationSeconds: 18_000),
                QuotaWindow(id: "secondary", label: "Weekly", remainingFraction: 0.61, resetAt: at(60 * 24 * 2 + 90), durationSeconds: 604_800),
            ]
        case .antigravity:
            // Labels mirror what CodexBar 0.85.0 reports for Antigravity; values are synthetic.
            plan = nil
            windows = [
                QuotaWindow(id: "primary", label: "Gemini Models", remainingFraction: 0.86, resetAt: at(60 * 24 * 6 + 202), durationSeconds: 604_800),
                QuotaWindow(id: "extra-0", label: "Gemini weekly", remainingFraction: 0.74, resetAt: at(60 * 24 * 6 + 202), durationSeconds: 604_800),
            ]
        }
        return UsageSnapshot(provider: provider, planLabel: plan, source: "fixture", fetchedAt: now, windows: windows, isFixture: true)
    }

    static func edgeSnapshot(for provider: AIProvider, now: Date) -> UsageSnapshot {
        let windows: [QuotaWindow]
        switch provider {
        case .codex:
            windows = [
                QuotaWindow(id: "primary", label: "Session", remainingFraction: 0, resetAt: now.addingTimeInterval(30)),
                QuotaWindow(id: "secondary", label: "Weekly", remainingFraction: 1, resetAt: nil),
            ]
        case .claude:
            windows = [
                QuotaWindow(id: "primary", label: "Session", remainingFraction: 0.2, resetAt: now.addingTimeInterval(-60)),
                QuotaWindow(id: "secondary", label: "Weekly", remainingFraction: 0.199, resetAt: now.addingTimeInterval(86_400 * 6)),
                QuotaWindow(id: "tertiary", label: "A very long model name that must truncate", remainingFraction: nil),
            ]
        case .antigravity:
            windows = []
        }
        return UsageSnapshot(provider: provider, source: "fixture", fetchedAt: now, windows: windows, isFixture: true)
    }
}
