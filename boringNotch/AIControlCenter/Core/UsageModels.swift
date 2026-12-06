//
//  UsageModels.swift
//  boringNotch – AI Control Center
//
//  Normalized, UI-facing usage models. The UI never reads raw CodexBar JSON;
//  adapters convert provider output into these types.
//
//  This file must stay free of app-only dependencies (Defaults, SwiftUI, …)
//  so it can be compiled by the standalone test package in `AIControlCenterTests/`.
//

import Foundation

enum AIProvider: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case codex
    case claude
    /// Google Antigravity. Replaces Gemini CLI, which Google shut down for consumers in June 2026.
    case antigravity

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        }
    }
}

/// One quota window (e.g. a 5-hour session or a weekly limit) as reported by the source.
struct QuotaWindow: Equatable, Identifiable, Sendable {
    /// Stable key within a snapshot, e.g. "primary", "secondary", "tertiary".
    let id: String
    /// Human-readable label, e.g. "Session", "Weekly", or a model name reported by the source.
    let label: String
    /// Remaining quota in 0...1. `nil` means the source did not report a usable value (shown as N/A).
    let remainingFraction: Double?
    /// Absolute reset time. `nil` means unknown.
    let resetAt: Date?
    /// Window length in seconds, when reported.
    let durationSeconds: Int?
    /// Model name when the window is model-specific.
    let modelLabel: String?

    init(
        id: String,
        label: String,
        remainingFraction: Double?,
        resetAt: Date? = nil,
        durationSeconds: Int? = nil,
        modelLabel: String? = nil
    ) {
        self.id = id
        self.label = label
        // Defensive: never let an out-of-range value reach the UI.
        if let value = remainingFraction, value.isFinite, (0...1).contains(value) {
            self.remainingFraction = value
        } else {
            self.remainingFraction = nil
        }
        self.resetAt = resetAt
        self.durationSeconds = durationSeconds
        self.modelLabel = modelLabel
    }
}

/// A successful usage reading for one provider.
struct UsageSnapshot: Equatable, Sendable {
    let provider: AIProvider
    /// Non-identifying label only (never an e-mail address or account id).
    let accountLabel: String?
    /// Plan label as reported by the source, e.g. "Plus". `nil` if unknown.
    let planLabel: String?
    /// Data source as reported by the source, e.g. "oauth", "web", "cli", or "fixture".
    let source: String?
    let fetchedAt: Date
    let windows: [QuotaWindow]
    /// `true` when the values are synthetic (fixture / preview). Must be surfaced in the UI.
    let isFixture: Bool

    init(
        provider: AIProvider,
        accountLabel: String? = nil,
        planLabel: String? = nil,
        source: String?,
        fetchedAt: Date,
        windows: [QuotaWindow],
        isFixture: Bool = false
    ) {
        self.provider = provider
        self.accountLabel = accountLabel
        self.planLabel = planLabel
        self.source = source
        self.fetchedAt = fetchedAt
        self.windows = windows
        self.isFixture = isFixture
    }

    /// The earliest known future reset among windows; used for the optional card-level hint.
    func nextReset(after now: Date) -> QuotaWindow? {
        windows
            .filter { ($0.resetAt ?? .distantPast) > now }
            .min { ($0.resetAt ?? .distantFuture) < ($1.resetAt ?? .distantFuture) }
    }
}

/// Why a fetch failed. Kept coarse on purpose: the UI only needs to pick the right guidance.
enum QuotaFetchError: Error, Equatable, Sendable {
    /// The CodexBar executable is not installed / not configured.
    case cliNotInstalled
    /// The provider needs the user to sign in (handled by CodexBar / the provider CLI, never by us).
    case authRequired(String?)
    /// The source does not support this provider or metric.
    case unsupported(String?)
    case timeout
    case invalidResponse(String)
    case providerFailure(String)
    case cancelled
}

/// Display status for a provider card, derived from `ProviderUsageState`.
enum ProviderStatus: Equatable, Sendable {
    /// Nothing requested yet.
    case idle
    /// First load in progress, no values to show.
    case loading
    /// Last fetch succeeded.
    case fresh
    /// Last fetch failed but a previous successful snapshot is shown.
    case stale
    /// The data source is not available (e.g. CLI not installed).
    case unavailable
    case authRequired
    case unsupported
    case error
}

/// Per-provider state held by `AIUsageManager`.
struct ProviderUsageState: Equatable, Sendable {
    var snapshot: UsageSnapshot?
    var lastError: QuotaFetchError?
    var isRefreshing: Bool = false
    var lastAttemptAt: Date?
    /// Local time of the last accepted snapshot (the snapshot's own `fetchedAt` comes from the source).
    var succeededAt: Date?

    var lastSuccessAt: Date? { snapshot?.fetchedAt }

    var status: ProviderStatus {
        if let error = lastError {
            if snapshot != nil, error != .cancelled { return .stale }
            switch error {
            case .cliNotInstalled: return .unavailable
            case .authRequired: return .authRequired
            case .unsupported: return .unsupported
            case .cancelled: return snapshot != nil ? .fresh : (isRefreshing ? .loading : .idle)
            case .timeout, .invalidResponse, .providerFailure: return .error
            }
        }
        if snapshot != nil { return .fresh }
        return isRefreshing ? .loading : .idle
    }
}
