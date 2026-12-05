//
//  UsageFormatting.swift
//  boringNotch – AI Control Center
//
//  Pure formatting helpers shared by the notch views and tests.
//

import Foundation

enum UsageFormatting {
    /// Below this remaining fraction a window is shown as a warning (colour + text).
    static let lowThreshold: Double = 0.20

    /// Whole percent, rounded DOWN so we never overstate what is left (19.9% → "19%").
    static func percent(_ fraction: Double?) -> Int? {
        guard let fraction, fraction.isFinite, (0...1).contains(fraction) else { return nil }
        return Int((fraction * 100 + 1e-9).rounded(.down))
    }

    static func percentText(_ fraction: Double?) -> String {
        percent(fraction).map { "\($0)%" } ?? "N/A"
    }

    static func isLow(_ fraction: Double?) -> Bool {
        guard let fraction, fraction.isFinite else { return false }
        return fraction < lowThreshold
    }

    /// Compact countdown, e.g. "2h 14m", "48m", "3d 4h", "<1m".
    /// Returns `nil` when the reset time is unknown, and "due" once it has passed
    /// (values are NOT assumed to be reset – the caller should re-query).
    static func countdown(to resetAt: Date?, now: Date) -> String? {
        guard let resetAt else { return nil }
        let seconds = Int(resetAt.timeIntervalSince(now).rounded(.down))
        if seconds <= 0 { return "due" }
        if seconds < 60 { return "<1m" }
        let minutes = seconds / 60
        let days = minutes / 1440
        let hours = (minutes % 1440) / 60
        let mins = minutes % 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h" }
        return "\(mins)m"
    }

    /// Spoken form for VoiceOver, e.g. "2 hours 14 minutes".
    static func spokenCountdown(to resetAt: Date?, now: Date) -> String? {
        guard let resetAt else { return nil }
        let interval = resetAt.timeIntervalSince(now)
        if interval <= 0 { return "reset due" }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = interval >= 86_400 ? [.day, .hour] : [.hour, .minute]
        return formatter.string(from: max(interval, 60)).map { "resets in \($0)" }
    }

    static func accessibilityLabel(provider: AIProvider, window: QuotaWindow, now: Date) -> String {
        var parts = ["\(provider.displayName) \(window.label)"]
        if let pct = percent(window.remainingFraction) {
            parts.append("\(pct) percent remaining")
            if isLow(window.remainingFraction) { parts.append("low") }
        } else {
            parts.append("not available")
        }
        if let reset = spokenCountdown(to: window.resetAt, now: now) { parts.append(reset) }
        return parts.joined(separator: ", ")
    }
}
