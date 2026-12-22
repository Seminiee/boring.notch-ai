//
//  CodexBarUsageParser.swift
//  boringNotch – AI Control Center
//
//  Converts `codexbar usage --format json` output into `UsageSnapshot`s.
//
//  SCHEMA STATUS (2026-12-05): checked against real output of CodexBar 0.85.0 (build 178) for
//  codex, claude, antigravity and gemini (error; Gemini CLI is discontinued and not an AIProvider). Shape: top-level array of entries; each entry has
//  `provider`, `source`, optional `rateWindowLabels`, and either `usage` (`primary/secondary/tertiary`
//  = {usedPercent 0–100, windowMinutes, resetsAt ISO-8601}, optional `extraRateWindows`) or
//  `error` ({kind, code, message}). Synthetic copies of this shape: AIControlCenterTests/…/Fixtures/cb085_*.
//

import Foundation

enum CodexBarParseResult: Equatable, Sendable {
    case snapshot(UsageSnapshot)
    case failure(AIProvider, QuotaFetchError)

    var provider: AIProvider {
        switch self {
        case .snapshot(let snapshot): return snapshot.provider
        case .failure(let provider, _): return provider
        }
    }
}

enum CodexBarUsageParser {
    /// Parses the CLI's stdout. Accepts either a single provider object or an array of them.
    /// Entries for providers this module does not know are skipped.
    /// Throws `QuotaFetchError.invalidResponse` when the payload is not JSON of the expected shape.
    static func parse(_ data: Data, now: Date = Date()) throws -> [CodexBarParseResult] {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw QuotaFetchError.invalidResponse("Output is not valid JSON")
        }

        let entries: [[String: Any]]
        if let object = root as? [String: Any] {
            entries = [object]
        } else if let array = root as? [Any] {
            entries = array.compactMap { $0 as? [String: Any] }
            if entries.count != array.count {
                throw QuotaFetchError.invalidResponse("Unexpected element in provider array")
            }
        } else {
            throw QuotaFetchError.invalidResponse("Unexpected top-level JSON type")
        }

        return try entries.compactMap { try parseEntry($0, now: now) }
    }

    // MARK: - Entry

    private static func parseEntry(_ entry: [String: Any], now: Date) throws -> CodexBarParseResult? {
        guard let providerID = entry["provider"] as? String else {
            throw QuotaFetchError.invalidResponse("Missing provider")
        }
        guard let provider = AIProvider(rawValue: providerID.lowercased()) else {
            // CodexBar 0.85.0 reports CLI argument errors as `"provider": "cli"`. Surface them instead of
            // silently returning nothing.
            if let error = entry["error"] as? [String: Any], (error["kind"] as? String) == "args" {
                // Fixed text only: provider-supplied messages are never stored (see classifyError).
                throw QuotaFetchError.invalidResponse("CodexBar rejected the command arguments")
            }
            return nil
        }

        if let error = entry["error"], !(error is NSNull) {
            // The built-in source (helper's NativeUsageFetcher) sends fixed codes, not text.
            if let object = error as? [String: Any], (object["kind"] as? String) == "native" {
                return .failure(provider, nativeError(code: object["code"] as? String, provider: provider))
            }
            return .failure(provider, classifyError(error))
        }

        guard let usage = entry["usage"] as? [String: Any] else {
            return .failure(provider, .invalidResponse("Missing usage object"))
        }

        // 0.85.0 puts `rateWindowLabels` at the entry level; the docs sample suggested `usage`. Accept both.
        let labels = (entry["rateWindowLabels"] as? [String: Any]) ?? (usage["rateWindowLabels"] as? [String: Any]) ?? [:]
        var windows: [QuotaWindow] = []
        for key in ["primary", "secondary", "tertiary"] {
            guard let value = usage[key], !(value is NSNull) else { continue }
            // A window that is present but not an object means the shape changed. Fail this provider
            // instead of returning an emptier "successful" snapshot that would replace good cached data.
            guard let raw = value as? [String: Any] else {
                return .failure(provider, .invalidResponse("Unexpected \(key) window shape"))
            }
            windows.append(parseWindow(id: key, raw: raw, labelOverride: labels[key] as? String))
        }
        // A usage object without any known window key is a shape we do not understand: fail the
        // provider (cached values stay, marked stale) instead of reporting an empty success.
        let windowKeys = ["primary", "secondary", "tertiary", "extraRateWindows"]
        if !windowKeys.contains(where: { usage.keys.contains($0) }) {
            return .failure(provider, .invalidResponse("No usage windows in CodexBar response"))
        }
        // Antigravity (0.85.0): `extraRateWindows: [{title, window: {...}, id}]`. The source id is opaque
        // and possibly account-specific, so it is not kept; a positional id is used instead.
        if let extrasValue = usage["extraRateWindows"], !(extrasValue is NSNull) {
            guard let extras = extrasValue as? [Any] else {
                return .failure(provider, .invalidResponse("Unexpected extra window list shape"))
            }
            for (index, item) in extras.enumerated() {
                guard let extra = item as? [String: Any], let raw = extra["window"] as? [String: Any] else {
                    return .failure(provider, .invalidResponse("Unexpected extra window shape"))
                }
                windows.append(parseWindow(id: "extra-\(index)", raw: raw, labelOverride: extra["title"] as? String))
            }
        }

        let identity = usage["identity"] as? [String: Any]
        let plan = (identity?["loginMethod"] as? String) ?? (usage["loginMethod"] as? String)

        let fetchedAt = (usage["updatedAt"] as? String).flatMap(parseDate) ?? now

        let snapshot = UsageSnapshot(
            provider: provider,
            // Intentionally NOT using accountEmail / accountOrganization: identifying data stays out of the UI and logs.
            accountLabel: nil,
            planLabel: plan.flatMap { plainDisplayText($0, maxLength: 20) }.map(formatPlan),
            source: (entry["source"] as? String).flatMap(normalizedSource),
            fetchedAt: fetchedAt,
            windows: windows,
            isFixture: false
        )
        return .snapshot(snapshot)
    }

    // MARK: - Source

    /// Source values observed in CodexBar 0.85.0 output or listed in its docs.
    static let knownSources: Set<String> = [
        "oauth", "web", "cli", "api", "local", "auto", "openai-web", "codex-cli", "claude",
        "claude-swap", "tcr", "codexbar-app",
        // Built-in source (no CodexBar)
        "native-oauth", "native-cli",
    ]

    /// Allowlist only: an unknown source value is dropped (shown as no source), never stored.
    static func normalizedSource(_ raw: String) -> String? {
        let value = raw.lowercased()
        return knownSources.contains(value) ? value : nil
    }

    /// External display text (window labels, plan names) is accepted only in a plain shape,
    /// otherwise nil and the caller uses its own default text. This is an allowlist, not a redaction:
    /// - at most 4 words separated by single spaces, total length <= `maxLength`;
    /// - every word (optionally wrapped in parentheses) is EITHER letters only, with optional
    ///   inner hyphens ("Session", "Gemini", "beta", "Pro-Max"), at most 16 letters per part,
    ///   OR a plain number/version ("4", "2.5").
    /// A word that mixes letters and digits ("sk-test12345", "abc123", "v2") is never accepted,
    /// whatever its length, so token-like values cannot pass.
    /// Words CodexBar (0.85.0) and the providers use for limit windows, models and plans.
    /// Unknown words → the app's own default label (never shown as-is).
    static let knownLabelWords: Set<String> = [
        // windows
        "session", "weekly", "daily", "monthly", "hourly", "window", "limit", "limits", "usage",
        "extra", "credits", "requests", "tokens", "five", "hour", "hours", "day", "days", "week",
        // providers / models
        "codex", "gpt", "mini", "nano", "claude", "sonnet", "opus", "haiku", "gemini", "models",
        "model", "flash", "lite", "antigravity", "agent", "review", "code", "spark",
        // plans / tiers
        "free", "plus", "pro", "max", "ultra", "team", "business", "enterprise", "edu",
        "standard", "premium", "beta", "preview", "x",
    ]

    static func plainDisplayText(_ raw: String, maxLength: Int) -> String? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        // No line breaks or tabs anywhere (ICU `$` would otherwise accept "Session\n").
        guard !text.isEmpty, text.count <= maxLength,
              text.rangeOfCharacter(from: .newlines) == nil, !text.contains("\t") else { return nil }
        let words = text.components(separatedBy: " ")
        guard words.count <= 4 else { return nil }
        let letterWord = #"^[A-Za-z]{1,16}(-[A-Za-z]{1,16})*$"#
        let numberWord = #"^[0-9]{1,4}(\.[0-9]{1,4})*$"#
        for word in words {
            var core = Substring(word)
            if core.hasPrefix("("), core.hasSuffix(")"), core.count > 2 {
                core = core.dropFirst().dropLast()
            }
            let w = String(core)
            if w.range(of: numberWord, options: .regularExpression) != nil { continue }
            // Letter words must also be known vocabulary (each hyphen part): a letters-only secret
            // ("abcdefXYZ") has the right shape but is not a word CodexBar uses for limits.
            guard w.range(of: letterWord, options: .regularExpression) != nil,
                  w.lowercased().split(separator: "-").allSatisfy({ knownLabelWords.contains(String($0)) })
            else { return nil }
        }
        // The first word must be a letter word (labels start with a name, not a number).
        guard words[0].first.map({ $0.isLetter || $0 == "(" }) == true else { return nil }
        return text
    }

    // MARK: - Window

    static func parseWindow(id: String, raw: [String: Any], labelOverride: String?) -> QuotaWindow {
        let minutes = intValue(raw["windowMinutes"])
        let remaining = doubleValue(raw["usedPercent"]).flatMap(remainingFraction(fromUsedPercent:))
        let resetAt = (raw["resetsAt"] as? String).flatMap(parseDate)
        // Labels come from the external tool: used only if they have a plain shape (allowlist).
        let label = labelOverride.flatMap { plainDisplayText($0, maxLength: 32) } ?? defaultLabel(id: id, minutes: minutes)
        return QuotaWindow(
            id: id,
            label: label,
            remainingFraction: remaining,
            resetAt: resetAt,
            durationSeconds: minutes.map { $0 * 60 },
            // CodexBar labels are display names ("Session", "Weekly", "Gemini Models"), not model ids.
            modelLabel: nil
        )
    }

    /// `usedPercent` is documented as 0–100. Anything else (NaN, negative, >100) is treated as unknown (N/A).
    static func remainingFraction(fromUsedPercent used: Double) -> Double? {
        guard used.isFinite, used >= 0, used <= 100 else { return nil }
        return (100 - used) / 100
    }

    static func defaultLabel(id: String, minutes: Int?) -> String {
        switch minutes {
        case 300?: return "Session"
        case 10080?: return "Weekly"
        case 1440?: return "Daily"
        case let m? where m > 0 && m % 1440 == 0: return "\(m / 1440)d window"
        case let m? where m > 0 && m % 60 == 0: return "\(m / 60)h window"
        case let m? where m > 0: return "\(m)m window"
        default:
            switch id {
            case "primary": return "Primary"
            case "secondary": return "Secondary"
            default: return "Additional"
            }
        }
    }

    private static func formatPlan(_ raw: String) -> String {
        guard let first = raw.first else { return raw }
        return first.uppercased() + raw.dropFirst()
    }

    // MARK: - Errors

    /// Classifies a CodexBar error payload (0.85.0: `{kind, code, message}`; a bare string is also accepted).
    ///
    /// Privacy: the provider-supplied text is used ONLY to pick the category and is then discarded.
    /// Stored errors carry fixed, app-authored text, so nothing the external tool prints (e-mails,
    /// tokens, paths in any format) can reach state, the UI or logs. (Codex review round 2, P1-2.)
    static func classifyError(_ error: Any) -> QuotaFetchError {
        var parts: [String] = []
        if let text = error as? String {
            parts.append(text)
        } else if let object = error as? [String: Any] {
            for key in ["message", "kind", "code", "type"] {
                if let value = object[key] as? String { parts.append(value) }
            }
        }
        let haystack = parts.joined(separator: " ").lowercased()
        // Timeouts first: "OAuth endpoint timed out" must not read as a sign-in problem
        // (that would wipe the cached values and pause automatic refresh for an hour).
        if haystack.contains("timed out") || haystack.contains("timeout") {
            return .timeout
        }
        // 0.85.0 example: "Not logged in to Gemini. Run 'gemini' in Terminal to authenticate."
        let authHints = ["auth", "login", "log in", "logged in", "sign in", "signed in", "signin", "credential", "unauthorized", "401", "expired"]
        if authHints.contains(where: haystack.contains) {
            return .authRequired(nil)
        }
        if haystack.contains("unsupported") || haystack.contains("not supported") {
            return .unsupported(nil)
        }
        return .providerFailure("CodexBar reported an error for this provider")
    }

    /// Built-in source error codes (BoringNotchXPCHelper/NativeUsageFetcher.swift `NativeUsageCode`)
    /// → app-authored text. Unknown codes get a generic message.
    static func nativeError(code: String?, provider: AIProvider) -> QuotaFetchError {
        switch code {
        case "not_signed_in"?:
            switch provider {
            case .codex: return .authRequired("Sign in with the Codex CLI (codex login)")
            case .claude: return .authRequired("Sign in to Claude Code on this Mac")
            case .antigravity: return .authRequired("Run agy in Terminal and sign in")
            }
        case "sign_in_expired"?:
            switch provider {
            case .codex: return .authRequired("Sign-in expired. Run codex once to renew it")
            case .claude: return .authRequired("Sign-in expired. Open Claude Code once to renew it")
            case .antigravity: return .authRequired("Sign-in expired. Run agy once to renew it")
            }
        case "unauthorized"?: return .authRequired("The service rejected the sign-in. Sign in again")
        // authRequired, not unsupported: the account changed, so the old plan limits must go
        // (the manager clears the cached snapshot only for authRequired). Review round 12, P1-3.
        case "api_key_login"?: return .authRequired("Signed in with an API key, which has no plan limits. Sign in with ChatGPT (codex login) to see them")
        case "tool_missing"?: return .unsupported("Antigravity CLI (agy) is not installed")
        case "timeout"?: return .timeout
        case "rate_limited"?: return .providerFailure("Too many usage checks right now. Will retry")
        case "network"?: return .providerFailure("Could not reach the service")
        case "server"?: return .providerFailure("The service is unavailable right now")
        case "bad_response"?: return .invalidResponse("Unrecognized usage response")
        case "login_expired"?: return .authRequired("The Claude login has expired. Run /login in Claude Code")
        case "renew_failed"?: return .providerFailure("Couldn't renew the sign-in. If this stays, open Claude Code once")
        case "tool_failed"?: return .providerFailure("agy did not report usage")
        default: return .providerFailure("Built-in usage check failed")
        }
    }

    // MARK: - Primitive helpers

    static func parseDate(_ string: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: string) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        guard let number = any as? NSNumber else { return nil }
        // Reject booleans that JSONSerialization also bridges to NSNumber.
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        return number.doubleValue
    }

    private static func intValue(_ any: Any?) -> Int? {
        guard let value = doubleValue(any), value.isFinite, value.rounded() == value,
              value >= 0, value <= Double(Int32.max) else { return nil }
        return Int(value)
    }
}
