//
//  AIProviderCard.swift
//  boringNotch – AI Control Center
//

import SwiftUI

/// Maximum windows shown per card; the open notch has a fixed height (see sizing/matters.swift).
private let maxVisibleWindows = 3

struct AIProviderCard: View {
    let provider: AIProvider
    let state: ProviderUsageState
    /// Sample (fixture) data: failure states are simulated, so no real action is suggested.
    var isSample: Bool = false

    var body: some View {
        // Re-render every 30s so countdowns stay current without a manager refresh.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 4) {
                header(now: context.date)
                content(now: context.date)
                Spacer(minLength: 0)
            }
        }
        .padding(AITheme.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: AITheme.cardCornerRadius, style: .continuous)
                .fill(AITheme.card)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(provider.displayName)
    }

    // MARK: Header

    @ViewBuilder
    private func header(now: Date) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(AITheme.accent(for: provider))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(provider.displayName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AITheme.primaryText)
                .lineLimit(1)
            if let plan = state.snapshot?.planLabel {
                Text(plan)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(AITheme.secondaryText)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(AITheme.track))
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            statusBadge
        }
        // Where the numbers came from (REQUIREMENTS §1 "조회 출처"): tooltip + VoiceOver.
        .help(sourceText)
        .accessibilityElement(children: .combine)
        .accessibilityHint(sourceText)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch state.status {
        case .stale:
            Label {
                Text(staleText)
            } icon: {
                Image(systemName: "clock.badge.exclamationmark")
            }
            .labelStyle(.titleAndIcon)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(Color.orange)
            .lineLimit(1)
            .help(errorDescription(state.lastError) ?? "Showing last successful value")
            .accessibilityLabel("Stale data. \(staleText)")
        case .fresh where state.isRefreshing:
            ProgressView().controlSize(.mini)
        default:
            EmptyView()
        }
    }

    /// Why the shown values are old: the reason is visible on the badge, not only in a tooltip.
    private var sourceText: String {
        guard let snapshot = state.snapshot else { return "" }
        let origin: String
        if snapshot.isFixture {
            origin = "sample data"
        } else if let source = snapshot.source, source.hasPrefix("native-") {
            origin = "Built-in (\(source.dropFirst("native-".count)))"
        } else {
            origin = "CodexBar (\(snapshot.source ?? "unknown source"))"
        }
        return "Source: \(origin) · fetched \(Self.stamp(snapshot.fetchedAt))"
    }

    private var staleText: String {
        let reason: String
        switch state.lastError {
        case .authRequired?: reason = "Sign-in needed"
        case .cliNotInstalled?: reason = "CodexBar not found"
        case .unsupported?: reason = "Not available"
        case .timeout?: reason = "Timed out"
        default: reason = "Stale"
        }
        guard let date = state.lastSuccessAt else { return reason }
        return "\(reason) · \(Self.stamp(date))"
    }

    /// Time only for today; date and time for anything older, so old values look old.
    static func stamp(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: Content

    @ViewBuilder
    private func content(now: Date) -> some View {
        switch state.status {
        case .idle, .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Loading…")
                    .font(.system(size: 11))
                    .foregroundStyle(AITheme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        case .fresh, .stale:
            windowsList(now: now)
        case .authRequired:
            message(icon: "person.crop.circle.badge.exclamationmark",
                    title: "Sign-in required",
                    detail: authDetail)
        case .unavailable:
            message(icon: "shippingbox",
                    title: "CodexBar not found",
                    detail: "Install CodexBar or set its path in AI settings.")
        case .unsupported:
            message(icon: "minus.circle",
                    title: "N/A",
                    detail: unsupportedDetail)
        case .error:
            message(icon: "exclamationmark.triangle",
                    title: state.lastError == .timeout ? "Timed out" : "Couldn't read usage",
                    detail: errorDescription(state.lastError) ?? "Unknown error")
        }
    }

    @ViewBuilder
    private func windowsList(now: Date) -> some View {
        let windows = state.snapshot?.windows ?? []
        if windows.isEmpty {
            Text("No limits reported · N/A")
                .font(.system(size: 11))
                .foregroundStyle(AITheme.secondaryText)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(windows.prefix(maxVisibleWindows)) { window in
                    QuotaRowView(provider: provider, window: window, now: now)
                }
                if windows.count > maxVisibleWindows {
                    // The notch height is fixed, so extra windows are listed in a tooltip and read
                    // out by VoiceOver instead of being dropped.
                    let hidden = windows.dropFirst(maxVisibleWindows)
                        .map { UsageFormatting.accessibilityLabel(provider: provider, window: $0, now: now) }
                    Text("+\(windows.count - maxVisibleWindows) more")
                        .font(.system(size: 9))
                        .foregroundStyle(AITheme.secondaryText)
                        .help(hidden.joined(separator: "\n"))
                        .accessibilityLabel(Text(hidden.joined(separator: ". ")))
                }
            }
        }
    }

    private func message(icon: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AITheme.primaryText)
                .lineLimit(1)
            Text(isSample ? "Simulated state in sample data. No action needed." : detail)
                .font(.system(size: 10))
                .foregroundStyle(AITheme.secondaryText)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// The source's specific (app-authored) hint when there is one.
    private var authDetail: String {
        if case .authRequired(let message?)? = state.lastError { return message }
        return "Sign in to \(provider.displayName) on this Mac."
    }

    private var unsupportedDetail: String {
        if case .unsupported(let message?)? = state.lastError { return message }
        return "This source does not report limits for \(provider.displayName)."
    }

    private func errorDescription(_ error: QuotaFetchError?) -> String? {
        switch error {
        case nil, .cancelled?: return nil
        case .cliNotInstalled?: return "CodexBar CLI not installed"
        case .authRequired(let message)?: return message ?? "Sign-in required"
        case .unsupported(let message)?: return message ?? "Not supported"
        case .timeout?: return "Timed out"
        case .invalidResponse(let message)?: return "Unexpected response: \(message)"
        case .providerFailure(let message)?: return message
        }
    }
}

struct QuotaRowView: View {
    let provider: AIProvider
    let window: QuotaWindow
    let now: Date

    private var isLow: Bool { UsageFormatting.isLow(window.remainingFraction) }
    private var valueColor: Color {
        if window.remainingFraction == nil { return AITheme.secondaryText }
        return isLow ? AITheme.danger : AITheme.primaryText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(window.label)
                    .font(.system(size: 10))
                    .foregroundStyle(AITheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(0)
                Spacer(minLength: 2)
                if let countdown = UsageFormatting.countdown(to: window.resetAt, now: now) {
                    Text(countdown)
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(AITheme.secondaryText)
                        .lineLimit(1)
                        .fixedSize()
                }
                if isLow {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(AITheme.danger)
                }
                Text(UsageFormatting.percentText(window.remainingFraction))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
            }
            QuotaBar(fraction: window.remainingFraction, color: isLow ? AITheme.danger : AITheme.accent(for: provider))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(UsageFormatting.accessibilityLabel(provider: provider, window: window, now: now))
    }
}

/// Fills by REMAINING fraction. `nil` (unknown) shows an empty dashed track, distinct from 0%.
struct QuotaBar: View {
    let fraction: Double?
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                if fraction == nil {
                    Capsule()
                        .strokeBorder(AITheme.track, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                } else {
                    Capsule().fill(AITheme.track)
                    Capsule()
                        .fill(color)
                        .frame(width: geo.size.width * CGFloat(fraction ?? 0))
                }
            }
        }
        .frame(height: AITheme.barHeight)
        .accessibilityHidden(true)
    }
}
