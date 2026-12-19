//
//  AIUsageView.swift
//  boringNotch – AI Control Center
//
//  The AI page shown in the open notch (tab `.ai`). Lays the provider cards out side by side
//  because the open notch height is fixed (`openNotchSize`, sizing/matters.swift).
//

import Defaults
import SwiftUI

struct AIUsageView: View {
    @ObservedObject var manager: AIUsageManager
    var openSettings: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Shown only for the real source: sample data needs no consent.
    @Default(.aiUsageSource) private var usageSource
    @Default(.aiCodexBarConsent) private var codexBarConsent
    @Default(.aiBuiltInConsent) private var builtInConsent
    /// Consent for the selected source (each source asks separately).
    private var consent: Bool {
        get { usageSource == .builtIn ? builtInConsent : codexBarConsent }
        nonmutating set { if usageSource == .builtIn { builtInConsent = newValue } else { codexBarConsent = newValue } }
    }

    @MainActor
    init(manager: AIUsageManager? = nil, openSettings: @escaping @MainActor () -> Void = AIUsageView.defaultOpenSettings) {
        let manager = manager ?? AIControlCenterController.shared.manager
        self.manager = manager
        self.openSettings = openSettings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            topBar
            if !consent && !manager.isFixtureSource {
                consentCard
            } else if manager.enabledProviders.isEmpty {
                Text("No AI providers enabled. Turn them on in AI settings.")
                    .font(.system(size: 11))
                    .foregroundStyle(AITheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(manager.enabledProviders) { provider in
                        AIProviderCard(provider: provider, state: manager.state(for: provider), isSample: manager.isFixtureSource)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            guard consent || manager.isFixtureSource else { return }
            // First visit before the first auto refresh finished: load now (coalesced if running).
            if manager.enabledProviders.contains(where: { manager.state(for: $0).status == .idle }) {
                manager.refresh()
            }
        }
    }

    /// REQUIREMENTS §6: ask before the user's sign-ins are read for the first time.
    private var consentCard: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Show your AI usage limits?")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AITheme.primaryText)
                Text("Reads your Codex, Claude and Antigravity sign-ins on this Mac (CLI login files, Claude Code's Keychain item, the agy CLI) only to ask each service for usage. Tokens are never stored.")
                    .font(.system(size: 10))
                    .foregroundStyle(AITheme.secondaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Allow") { consent = true }   // no Return shortcut: consent must be a deliberate click
                .controlSize(.small)
                .accessibilityHint("Allows reading your sign-ins to show usage")
            Button("Not now", action: openSettings)
                .controlSize(.small)
                .buttonStyle(.plain)
                .foregroundStyle(AITheme.secondaryText)
        }
        .padding(AITheme.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AITheme.cardCornerRadius, style: .continuous).fill(AITheme.card))
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            Text("AI Control Center")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AITheme.primaryText)
                .lineLimit(1)
            if manager.isFixtureSource {
                Text("SAMPLE DATA")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.yellow))
                    .help("Synthetic fixture values – not your real usage")
                    .accessibilityLabel("Sample data, not real usage")
            }
            Spacer(minLength: 4)
            Text(syncText)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(AITheme.secondaryText)
                .lineLimit(1)
            Button {
                manager.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(manager.isRefreshing && !reduceMotion ? 360 : 0))
                    .animation(
                        manager.isRefreshing && !reduceMotion
                            ? .linear(duration: 1).repeatForever(autoreverses: false)
                            : .default,
                        value: manager.isRefreshing
                    )
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(AITheme.primaryText)
            .disabled(manager.isRefreshing || !manager.fetchingAllowed)
            .help(manager.fetchingAllowed ? "Refresh" : "Allow access first")
            .accessibilityLabel(manager.isRefreshing ? "Refreshing" : "Refresh AI usage")

            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(AITheme.primaryText)
            .help("AI settings")
            .accessibilityLabel("AI settings")
        }
    }

    private var syncText: String {
        if manager.isRefreshing { return "Syncing…" }
        if let date = manager.lastSuccessfulRefreshAt {
            return "Synced \(AIProviderCard.stamp(date))"
        }
        return "Not synced"
    }

    @MainActor static func defaultOpenSettings() {
        SettingsRouter.shared.request("AI")
        DispatchQueue.main.async {
            SettingsWindowController.shared.showWindow()
        }
    }
}

#Preview("Fixture – normal") {
    let manager = AIUsageManager(source: FixtureQuotaProvider(scenario: .normal, latency: .zero))
    return AIUsageView(manager: manager, openSettings: {})
        .padding(12)
        .frame(width: 616, height: 150)
        .background(.black)
        .task { await manager.refresh().value }
}

#Preview("Fixture – mixed states") {
    let manager = AIUsageManager(source: FixtureQuotaProvider(scenario: .mixedStates, latency: .zero))
    return AIUsageView(manager: manager, openSettings: {})
        .padding(12)
        .frame(width: 616, height: 150)
        .background(.black)
        .task { await manager.refresh().value }
}

#Preview("Fixture – edge values") {
    let manager = AIUsageManager(source: FixtureQuotaProvider(scenario: .edgeValues, latency: .zero))
    return AIUsageView(manager: manager, openSettings: {})
        .padding(12)
        .frame(width: 616, height: 150)
        .background(.black)
        .task { await manager.refresh().value }
}
