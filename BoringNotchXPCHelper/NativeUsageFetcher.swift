//
//  NativeUsageFetcher.swift
//  BoringNotchXPCHelper – AI Control Center (fork)
//
//  Built-in usage source: reads each provider's own sign-in on this Mac and asks the provider for
//  the remaining limits, without CodexBar. Approach adapted from CodexBar (MIT, Peter Steinberger):
//  - Codex: ~/.codex/auth.json (owned by the Codex CLI) → GET chatgpt.com/backend-api/wham/usage
//  - Claude: Keychain item "Claude Code-credentials" (read with /usr/bin/security, which Claude Code
//    itself uses to write it) or ~/.claude/.credentials.json → GET api.anthropic.com/api/oauth/usage
//  - Antigravity: `agy usage --json` (Google's documented CLI command; agy uses its own sign-in)
//
//  Rules
//  - Sign-ins are only READ. This code never calls a token endpoint and never writes, logs or passes
//    tokens to the app: refreshing them itself would rotate the CLI's refresh token and sign it out.
//    An expired Claude token is renewed by Claude Code itself: the helper runs `claude -p /usage`
//    (no model call) and reads the Keychain item again. Other tools renew when they next run.
//  - Requests go only to the fixed hosts above, never follow redirects, send no cookies, use no cache.
//  - The result is CodexBar-shaped JSON (see CodexBarUsageParser) carrying only numbers, fixed
//    labels and fixed error codes, so the app's parser, allowlists and privacy rules apply unchanged.
//  - Executed programs are signature-checked: /usr/bin/security (Apple), agy (Google's team).
//
//  Pure Foundation + Security so the test package can compile it (AIControlCenterTests).
//

import Foundation
import Security

/// Fixed error codes sent to the app (mapped to app-authored text by CodexBarUsageParser).
enum NativeUsageCode: String, Sendable {
    case notSignedIn = "not_signed_in"
    case signInExpired = "sign_in_expired"
    case unauthorized
    case rateLimited = "rate_limited"
    case network
    case timeout
    case server
    case badResponse = "bad_response"
    case apiKeyLogin = "api_key_login"
    case toolMissing = "tool_missing"
    case toolFailed = "tool_failed"
    case renewFailed = "renew_failed"
    case loginExpired = "login_expired"
}

final class NativeUsageFetcher: @unchecked Sendable {
    static let agyRequirement = #"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "EQHXZ8M8AV""#
    static let claudeRequirement = #"identifier "com.anthropic.claude-code" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "Q6L2SF6YDW""#
    static let securityToolRequirement = #"identifier "com.apple.security" and anchor apple"#
    static let codexUsageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    static let claudeUsageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let maxResponseBytes = 1 << 20

    let homeDirectory: String
    private let agyRunner: CodexBarProcessRunner
    private let securityRunner: CodexBarProcessRunner
    /// Separate runner that `cancel(before:)` never touches: killing Claude Code between the server
    /// rotating its refresh token and the Keychain write could sign the user out.
    private let renewalRunner: CodexBarProcessRunner
    private let renewalLock = NSLock()
    private var renewalInFlight: DispatchGroup?
    private var lastFailedRenewal: Date?
    /// How long a usage request waits for a renewal. The renewal itself is not stopped then.
    static let renewalWait: TimeInterval = 30
    /// Metadata of a renewal run (outcome, exit code, seconds) for the helper's log. Never tokens.
    var onRenewal: (@Sendable (String) -> Void)?
    static let renewalCooldown: TimeInterval = 5 * 60
    private let session: URLSession

    private let lock = NSLock()
    private var cancelledBefore = Int.min
    private var activeTasks: [Int: (epoch: Int, task: URLSessionTask)] = [:]
    private var nextTaskID = 0

    init(homeDirectory: String = NSHomeDirectory()) {
        self.homeDirectory = homeDirectory
        agyRunner = CodexBarProcessRunner(requirement: Self.agyRequirement, timeout: 60, homeDirectory: homeDirectory)
        securityRunner = CodexBarProcessRunner(requirement: Self.securityToolRequirement, timeout: 10, homeDirectory: homeDirectory)
        renewalRunner = CodexBarProcessRunner(requirement: Self.claudeRequirement, timeout: 10 * 60, homeDirectory: homeDirectory)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    // MARK: - Cancellation (same epoch scheme as CodexBarProcessRunner)

    func cancel(before epoch: Int) {
        lock.lock()
        cancelledBefore = max(cancelledBefore, epoch)
        let tasks = activeTasks.values.filter { $0.epoch < epoch }.map(\.task)
        lock.unlock()
        tasks.forEach { $0.cancel() }
        agyRunner.cancel(before: epoch)
        securityRunner.cancel(before: epoch)
    }

    func cancelAll() { cancel(before: Int.max) }

    private func isCancelled(_ epoch: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return epoch < cancelledBefore
    }

    // MARK: - Entry point

    /// CodexBar-shaped JSON for `providerID` (one entry, usage or error), or status `.cancelled`.
    func fetch(providerID: String, epoch: Int = Int.max - 1) -> CodexBarRunResult {
        guard CodexBarProcessRunner.allowedProviders.contains(providerID) else {
            return CodexBarRunResult(status: .invalidRequest, exitCode: -1, stdout: Data())
        }
        if isCancelled(epoch) { return Self.cancelledResult }
        let entry: [String: Any]?
        switch providerID {
        case "codex": entry = fetchCodex(epoch: epoch)
        case "claude": entry = fetchClaude(epoch: epoch)
        default: entry = fetchAntigravity(epoch: epoch)
        }
        guard let entry, !isCancelled(epoch),
              let data = try? JSONSerialization.data(withJSONObject: [entry], options: [.sortedKeys]) else {
            return Self.cancelledResult
        }
        return CodexBarRunResult(status: .completed, exitCode: 0, stdout: data)
    }

    private static let cancelledResult = CodexBarRunResult(status: .cancelled, exitCode: -1, stdout: Data())

    // MARK: - Codex

    private func fetchCodex(epoch: Int) -> [String: Any]? {
        let source = "native-oauth"
        let authURL = URL(fileURLWithPath: homeDirectory).appendingPathComponent(".codex/auth.json")
        guard let authData = Self.readSmallFile(authURL) else {
            return Self.errorEntry("codex", source: source, .notSignedIn)
        }
        let credentials: CodexCredentials
        switch Self.codexCredentials(from: authData) {
        case .success(let value): credentials = value
        case .failure(let code): return Self.errorEntry("codex", source: source, code.code)
        }
        var headers = [
            "Authorization": "Bearer \(credentials.accessToken)",
            "Accept": "application/json",
            "User-Agent": "codex-cli",
        ]
        if let account = credentials.accountID { headers["ChatGPT-Account-Id"] = account }
        switch get(Self.codexUsageURL, headers: headers, epoch: epoch) {
        case .cancelled: return nil
        case .failed(let code): return Self.errorEntry("codex", source: source, code)
        case .response(let status, let body):
            switch status {
            case 200: return Self.codexEntry(fromUsage: body) ?? Self.errorEntry("codex", source: source, .badResponse)
            case 401: return Self.errorEntry("codex", source: source, .signInExpired)
            case 403: return Self.errorEntry("codex", source: source, .unauthorized)
            default: return Self.errorEntry("codex", source: source, Self.code(forHTTPStatus: status))
            }
        }
    }

    struct CodexCredentials: Equatable {
        let accessToken: String
        let accountID: String?
    }

    struct CodeError: Error, Equatable { let code: NativeUsageCode }

    /// Parses ~/.codex/auth.json. Expired access tokens are reported, not refreshed.
    static func codexCredentials(from data: Data, now: Date = Date()) -> Result<CodexCredentials, CodeError> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(CodeError(code: .notSignedIn))
        }
        let tokens = root["tokens"] as? [String: Any]
        guard let token = (tokens?["access_token"] as? String) ?? (tokens?["accessToken"] as? String), !token.isEmpty else {
            // An API-key login has no ChatGPT plan limits to show.
            if let key = root["OPENAI_API_KEY"] as? String, !key.isEmpty { return .failure(CodeError(code: .apiKeyLogin)) }
            return .failure(CodeError(code: .notSignedIn))
        }
        if let expiry = jwtExpiry(token), expiry <= now { return .failure(CodeError(code: .signInExpired)) }
        let account = (tokens?["account_id"] as? String) ?? (tokens?["accountId"] as? String)
        return .success(CodexCredentials(accessToken: token, accountID: account.flatMap { $0.isEmpty ? nil : $0 }))
    }

    /// `wham/usage` → CodexBar-shaped entry. nil if the shape is not understood.
    static func codexEntry(fromUsage data: Data) -> [String: Any]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var usage: [String: Any] = [:]
        if let rateLimit = root["rate_limit"] as? [String: Any] {
            if let w = codexWindow(rateLimit["primary_window"]) { usage["primary"] = w }
            if let w = codexWindow(rateLimit["secondary_window"]) { usage["secondary"] = w }
        }
        var extras: [[String: Any]] = []
        for item in (root["additional_rate_limits"] as? [Any]) ?? [] {
            guard let limit = item as? [String: Any], let rateLimit = limit["rate_limit"] as? [String: Any] else { continue }
            let name = ((limit["limit_name"] as? String) ?? (limit["metered_feature"] as? String) ?? "").lowercased()
            // Only known model families get a name; others use the app's default label.
            let family: String? = name.contains("spark") ? "Codex Spark" : nil
            for (key, weekly) in [("primary_window", false), ("secondary_window", true)] {
                guard let window = codexWindow(rateLimit[key]) else { continue }
                var extra: [String: Any] = ["window": window]
                if let family { extra["title"] = weekly ? "\(family) Weekly" : family }
                extras.append(extra)
            }
        }
        if !extras.isEmpty { usage["extraRateWindows"] = extras }
        guard !usage.isEmpty else { return nil }
        if let plan = (root["plan_type"] as? String).flatMap(plainLabel) { usage["loginMethod"] = plan }
        return ["provider": "codex", "source": "native-oauth", "usage": usage]
    }

    private static func codexWindow(_ value: Any?) -> [String: Any]? {
        guard let raw = value as? [String: Any], let used = number(raw["used_percent"]) else { return nil }
        var window: [String: Any] = ["usedPercent": used]
        // Range-checked before Int(): an out-of-range Double would trap and take the helper down.
        if let seconds = number(raw["limit_window_seconds"]), seconds > 0, seconds < 1e9 { window["windowMinutes"] = Int(seconds / 60) }
        if let resetAt = number(raw["reset_at"]), resetAt > 0, resetAt < 1e11 {
            window["resetsAt"] = isoString(Date(timeIntervalSince1970: resetAt))
        } else if let after = number(raw["reset_after_seconds"]), after >= 0, after < 1e9 {
            window["resetsAt"] = isoString(Date().addingTimeInterval(after))
        }
        return window
    }

    // MARK: - Claude

    private func fetchClaude(epoch: Int) -> [String: Any]? {
        let source = "native-oauth"
        let resolved = Self.resolveClaudeCredentials(
            read: { self.readClaudeCredentials(epoch: epoch) },
            renew: { self.renewClaudeSignIn(epoch: epoch) })
        let credentials: ClaudeCredentials
        switch resolved {
        case .success(let value): credentials = value
        case .failure(let code): return Self.errorEntry("claude", source: source, code.code)
        case nil: return nil
        }
        let headers = [
            "Authorization": "Bearer \(credentials.accessToken)",
            "anthropic-beta": "oauth-2025-04-20",
            "Accept": "application/json",
            "User-Agent": "claude-cli/2.1.0 (external, cli)",
        ]
        switch get(Self.claudeUsageURL, headers: headers, epoch: epoch) {
        case .cancelled: return nil
        case .failed(let code): return Self.errorEntry("claude", source: source, code)
        case .response(let status, let body):
            switch status {
            case 200:
                return Self.claudeEntry(fromUsage: body, plan: credentials.plan)
                    ?? Self.errorEntry("claude", source: source, .badResponse)
            case 401: return Self.errorEntry("claude", source: source, .signInExpired)
            case 403: return Self.errorEntry("claude", source: source, .unauthorized)
            default: return Self.errorEntry("claude", source: source, Self.code(forHTTPStatus: status))
            }
        }
    }

    /// The Keychain item via /usr/bin/security (no prompt: Claude Code writes it with that tool),
    /// else the credentials file Claude Code uses when the Keychain is not available.
    enum CredentialRead { case found(Data), missing, timedOut, cancelled }
    enum Renewal { case ran, timedOut, unavailable, coolingDown, cancelled }

    /// Reads the sign-in; if its access token has expired, has Claude Code renew it and reads again.
    /// Success is judged only by what the Keychain holds afterwards. nil = cancelled.
    static func resolveClaudeCredentials(now: () -> Date = { Date() },
                                         read: () -> CredentialRead,
                                         renew: () -> Renewal) -> Result<ClaudeCredentials, CodeError>? {
        func parse(_ read: CredentialRead) -> (Result<ClaudeCredentials, CodeError>, Data?)? {
            switch read {
            case .found(let data): return (claudeCredentials(from: data, now: now()), data)
            case .cancelled: return nil
            // A slow Keychain is not a sign-out: signing out would wipe the cached values (round 12, P2-11).
            case .timedOut: return (.failure(CodeError(code: .timeout)), nil)
            case .missing: return (.failure(CodeError(code: .notSignedIn)), nil)
            }
        }
        guard let (first, data) = parse(read()) else { return nil }
        guard case .failure(let error) = first, error.code == .signInExpired else { return first }
        // The login itself (refresh token) has expired: renewing cannot help, only signing in again.
        if let data, refreshTokenExpired(data, now: now()) { return .failure(CodeError(code: .loginExpired)) }

        let renewal = renew()
        switch renewal {
        case .cancelled: return nil
        case .unavailable: return first   // no verifiable Claude Code: the user has to open it
        case .ran, .timedOut, .coolingDown: break
        }
        guard let (second, _) = parse(read()) else { return nil }
        guard case .failure(let after) = second, after.code == .signInExpired else { return second }
        // Still expired although the sign-in should be renewable (offline, Claude Code error):
        // keep the cached values instead of treating it as signed out.
        return .failure(CodeError(code: renewal == .timedOut ? .timeout : .renewFailed))
    }

    static func refreshTokenExpired(_ data: Data, now: Date) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let ms = number(oauth["refreshTokenExpiresAt"]) else { return false }
        return Date(timeIntervalSince1970: ms / 1000) <= now
    }

    static func claudeCandidates(home: String) -> [String] {
        [home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    }

    static let claudeRenewalArguments = ["-p", "/usage", "--output-format", "json",
                                         "--no-session-persistence", "--safe-mode", "--strict-mcp-config"]

    /// Runs Claude Code's own `/usage` command (no model call, no quota) in an empty directory, so
    /// that Claude Code renews and stores its sign-in. One at a time, with a cooldown after failures.
    /// The run is never cut short by a cancel or by the request's wait: killing Claude Code between
    /// the server rotating its refresh token and the Keychain write could sign the user out. The
    /// runner's own 10-minute limit only guards against a hung process.
    private func renewClaudeSignIn(epoch: Int) -> Renewal {
        // Consent may have been withdrawn: do not start anything for a cancelled request.
        if isCancelled(epoch) { return .cancelled }
        renewalLock.lock()
        let group: DispatchGroup
        if let running = renewalInFlight {
            group = running
            renewalLock.unlock()
        } else {
            if let failed = lastFailedRenewal, Date().timeIntervalSince(failed) < Self.renewalCooldown {
                renewalLock.unlock()
                return .coolingDown
            }
            let executable = Self.claudeCandidates(home: homeDirectory).lazy
                .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
                .first { FileManager.default.isExecutableFile(atPath: $0.path) && self.renewalRunner.verifySignature($0) }
            guard let executable else {
                renewalLock.unlock()
                return .unavailable
            }
            if isCancelled(epoch) {
                renewalLock.unlock()
                return .cancelled
            }
            group = DispatchGroup()
            renewalInFlight = group
            group.enter()
            renewalLock.unlock()
            DispatchQueue.global(qos: .utility).async {
                self.runClaudeRenewal(executable)
                group.leave()
            }
        }
        let finished = group.wait(timeout: .now() + Self.renewalWait) == .success
        if isCancelled(epoch) { return .cancelled }
        return finished ? .ran : .timedOut
    }

    private func runClaudeRenewal(_ executable: URL) {
        var renewed = false
        defer {
            renewalLock.lock()
            lastFailedRenewal = renewed ? nil : Date()
            renewalInFlight = nil
            renewalLock.unlock()
        }
        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("bn-claude-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])) != nil else { return }
        defer { try? FileManager.default.removeItem(at: workDir) }

        let started = Date()
        let result = renewalRunner.run(executable: executable, arguments: Self.claudeRenewalArguments,
                                       environment: Self.claudeRenewalEnvironment,
                                       workingDirectory: workDir.path)
        if case .found(let data) = readClaudeCredentials(epoch: Int.max - 1),
           case .success = Self.claudeCredentials(from: data) { renewed = true }
        onRenewal?("run=\(result.status) exit=\(result.exitCode) seconds=\(String(format: "%.1f", Date().timeIntervalSince(started))) renewed=\(renewed)")
    }

    /// No updater, telemetry or error reports. Do not add CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC:
    /// with it `/usage` makes no request at all, so nothing would be renewed.
    static let claudeRenewalEnvironment = ["DISABLE_AUTOUPDATER": "1", "DISABLE_TELEMETRY": "1",
                                           "DISABLE_ERROR_REPORTING": "1"]

    private func readClaudeCredentials(epoch: Int) -> CredentialRead {
        let tool = URL(fileURLWithPath: "/usr/bin/security")
        let result = securityRunner.run(executable: tool,
                                        arguments: ["find-generic-password", "-s", "Claude Code-credentials", "-w"],
                                        epoch: epoch)
        if result.status == .completed, result.exitCode == 0, !result.stdout.isEmpty {
            return .found(result.stdout)
        }
        if result.status == .cancelled { return .cancelled }
        if let file = Self.readSmallFile(URL(fileURLWithPath: homeDirectory).appendingPathComponent(".claude/.credentials.json")) {
            return .found(file)
        }
        return result.status == .timedOut ? .timedOut : .missing
    }

    struct ClaudeCredentials: Equatable {
        let accessToken: String
        let plan: String?
    }

    static func claudeCredentials(from data: Data, now: Date = Date()) -> Result<ClaudeCredentials, CodeError> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else {
            return .failure(CodeError(code: .notSignedIn))
        }
        // expiresAt is in milliseconds. A minute of margin: a token about to expire would fail mid-request.
        if let ms = number(oauth["expiresAt"]), Date(timeIntervalSince1970: ms / 1000) <= now.addingTimeInterval(60) {
            return .failure(CodeError(code: .signInExpired))
        }
        return .success(ClaudeCredentials(accessToken: token, plan: oauth["subscriptionType"] as? String))
    }

    /// `/api/oauth/usage` → CodexBar-shaped entry. `utilization` is a percentage (0–100).
    static func claudeEntry(fromUsage data: Data, plan: String?) -> [String: Any]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var usage: [String: Any] = [:]
        if let w = claudeWindow(root["five_hour"], minutes: 300) { usage["primary"] = w }
        if let w = claudeWindow(root["seven_day"], minutes: 10080) { usage["secondary"] = w }
        var labels: [String: String] = [:]
        if let w = claudeWindow(root["seven_day_sonnet"], minutes: 10080) {
            usage["tertiary"] = w
            labels["tertiary"] = "Sonnet Weekly"
        }
        if let w = claudeWindow(root["seven_day_opus"], minutes: 10080) {
            usage["extraRateWindows"] = [["title": "Opus Weekly", "window": w]]
        }
        guard !usage.isEmpty else { return nil }
        if let plan = plan.flatMap(plainLabel) { usage["loginMethod"] = plan }
        var entry: [String: Any] = ["provider": "claude", "source": "native-oauth", "usage": usage]
        if !labels.isEmpty { entry["rateWindowLabels"] = labels }
        return entry
    }

    private static func claudeWindow(_ value: Any?, minutes: Int) -> [String: Any]? {
        guard let raw = value as? [String: Any], let used = number(raw["utilization"]) else { return nil }
        var window: [String: Any] = ["usedPercent": used, "windowMinutes": minutes]
        if let reset = (raw["resets_at"] as? String).flatMap(parseDate) { window["resetsAt"] = isoString(reset) }
        return window
    }

    // MARK: - Antigravity

    static func agyCandidates(home: String) -> [String] {
        [home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
    }

    private func fetchAntigravity(epoch: Int) -> [String: Any]? {
        let source = "native-cli"
        let executable = Self.agyCandidates(home: homeDirectory).lazy
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) && self.agyRunner.verifySignature($0) }
        guard let executable else { return Self.errorEntry("antigravity", source: source, .toolMissing) }

        // A private empty working directory: agy must not look at (or ask for) the user's folders.
        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("bn-agy-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])) != nil else {
            return Self.errorEntry("antigravity", source: source, .toolFailed)
        }
        defer { try? FileManager.default.removeItem(at: workDir) }

        let result = agyRunner.run(executable: executable, arguments: ["usage", "--json"], epoch: epoch,
                                   environment: ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"],
                                   workingDirectory: workDir.path)
        switch result.status {
        case .cancelled: return nil
        case .timedOut: return Self.errorEntry("antigravity", source: source, .timeout)
        case .notFound: return Self.errorEntry("antigravity", source: source, .toolMissing)
        case .completed:
            return Self.antigravityEntry(fromReport: result.stdout)
                ?? Self.errorEntry("antigravity", source: source, Self.agyFailureCode(result.stdout))
        default: return Self.errorEntry("antigravity", source: source, .toolFailed)
        }
    }

    /// `agy usage --json` → CodexBar-shaped entry (one extra window per quota bucket).
    static func antigravityEntry(fromReport data: Data) -> [String: Any]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let payload: [String: Any]?
        if let command = root["command"] as? [String: Any] {
            guard (root["status"] as? String) == "SUCCESS", (command["name"] as? String) == "usage" else { return nil }
            payload = command["data"] as? [String: Any]
        } else {
            payload = root
        }
        var extras: [[String: Any]] = []
        for groupValue in (payload?["groups"] as? [Any]) ?? [] {
            guard let group = groupValue as? [String: Any] else { continue }
            let groupName = ((group["display_name"] as? String) ?? (group["displayName"] as? String) ?? (group["name"] as? String))
                .flatMap(plainLabel)
            let buckets = ((group["buckets"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
                .filter { ($0["disabled"] as? Bool) != true }
            for bucket in buckets {
                let remaining = number(bucket["remaining_fraction"]) ?? number(bucket["remainingFraction"])
                guard let remaining, remaining >= 0, remaining <= 1 else { continue }
                let windowName = (bucket["window"] as? String).flatMap(plainLabel)?.lowercased()
                var window: [String: Any] = ["usedPercent": (1 - remaining) * 100]
                if let minutes = agyWindowMinutes(windowName) { window["windowMinutes"] = minutes }
                let resetText = (bucket["reset_time"] as? String) ?? (bucket["resetTime"] as? String)
                if let reset = resetText.flatMap(parseDate) { window["resetsAt"] = isoString(reset) }
                var extra: [String: Any] = ["window": window]
                if let groupName {
                    // One bucket: the group's name ("Gemini Models"). Several: add the window word.
                    extra["title"] = buckets.count > 1 && windowName != nil
                        ? "\(groupName) \(windowName!.capitalized)" : groupName
                }
                extras.append(extra)
            }
        }
        guard !extras.isEmpty else { return nil }
        return ["provider": "antigravity", "source": "native-cli", "usage": ["extraRateWindows": extras]]
    }

    static func agyWindowMinutes(_ window: String?) -> Int? {
        switch window {
        case "weekly"?, "week"?, "7d"?: return 10080
        case "daily"?, "day"?, "24h"?: return 1440
        case "5h"?, "five_hour"?, "session"?: return 300
        case "hourly"?, "1h"?: return 60
        default: return nil
        }
    }

    /// A failed report is only inspected for a sign-in hint; its text is not kept.
    static func agyFailureCode(_ data: Data) -> NativeUsageCode {
        let text = (String(data: data.prefix(64 << 10), encoding: .utf8) ?? "").lowercased()
        let signInHints = ["not logged in", "log in", "login", "sign in", "signed in", "unauthenticated", "auth"]
        return signInHints.contains(where: text.contains) ? .notSignedIn : .toolFailed
    }

    // MARK: - HTTP

    enum HTTPOutcome {
        case response(Int, Data)
        case failed(NativeUsageCode)
        case cancelled
    }

    private func get(_ url: URL, headers: [String: String], epoch: Int) -> HTTPOutcome {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        let done = DispatchSemaphore(value: 0)
        let box = OutcomeBox()
        let task = session.dataTask(with: request) { data, response, error in
            if let error = error as? URLError {
                switch error.code {
                case .cancelled: box.set(.cancelled)
                case .timedOut: box.set(.failed(.timeout))
                default: box.set(.failed(.network))
                }
            } else if let http = response as? HTTPURLResponse {
                let body = data ?? Data()
                box.set(body.count > Self.maxResponseBytes ? .failed(.badResponse) : .response(http.statusCode, body))
            }
            done.signal()
        }
        lock.lock()
        let cancelled = epoch < cancelledBefore
        let id = nextTaskID
        nextTaskID += 1
        if !cancelled { activeTasks[id] = (epoch, task) }
        lock.unlock()
        if cancelled { return .cancelled }
        task.resume()
        done.wait()
        lock.lock(); activeTasks[id] = nil; lock.unlock()
        return isCancelled(epoch) ? .cancelled : box.value
    }

    static func code(forHTTPStatus status: Int) -> NativeUsageCode {
        switch status {
        case 429: return .rateLimited
        case 500...599: return .server
        default: return .badResponse
        }
    }

    // MARK: - Helpers

    static func errorEntry(_ provider: String, source: String, _ code: NativeUsageCode) -> [String: Any] {
        ["provider": provider, "source": source, "error": ["kind": "native", "code": code.rawValue]]
    }

    /// External names (plan, quota group) pass the helper only in a plain shape, so the XPC reply
    /// itself carries no free text (round 12, P2-9). The app's parser applies its own allowlist on top.
    static func plainLabel(_ text: String) -> String? {
        text.range(of: #"^[A-Za-z][A-Za-z ()-]{0,31}$"#, options: .regularExpression) != nil ? text : nil
    }

    static func readSmallFile(_ url: URL) -> Data? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber, size.intValue <= maxResponseBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    /// `exp` of a JWT (no signature check: only used to avoid sending a token known to be expired).
    static func jwtExpiry(_ token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = number(payload["exp"]) else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    static func parseDate(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }

    static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: NativeUsageFetcher.HTTPOutcome = .failed(.network)
    func set(_ value: NativeUsageFetcher.HTTPOutcome) { lock.lock(); stored = value; lock.unlock() }
    var value: NativeUsageFetcher.HTTPOutcome { lock.lock(); defer { lock.unlock() }; return stored }
}

/// Never follows a redirect: the Authorization header must only ever reach the fixed host.
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
