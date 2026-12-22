import XCTest
@testable import AIControlCenterCore
@testable import HelperRunner

// Built-in usage source (BoringNotchXPCHelper/NativeUsageFetcher.swift). All values are synthetic:
// shapes follow the providers' responses as observed on 2026-12-19, numbers and ids are made up.

final class NativeUsageTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    /// Helper output → the app's parser, as in the real pipeline.
    private func parse(_ entry: [String: Any]?, file: StaticString = #filePath, line: UInt = #line) throws -> CodexBarParseResult {
        let entry = try XCTUnwrap(entry, file: file, line: line)
        let data = try JSONSerialization.data(withJSONObject: [entry])
        let results = try CodexBarUsageParser.parse(data)
        return try XCTUnwrap(results.first, file: file, line: line)
    }

    private func snapshot(_ result: CodexBarParseResult, file: StaticString = #filePath, line: UInt = #line) throws -> UsageSnapshot {
        guard case .snapshot(let snapshot) = result else {
            XCTFail("expected a snapshot, got \(result)", file: file, line: line)
            throw XCTSkip()
        }
        return snapshot
    }

    // MARK: Codex

    func testCodexUsageBecomesSessionAndWeekly() throws {
        let body = json("""
        {"plan_type":"plus","email":"someone@example.com","account_id":"acct-123",
         "rate_limit":{"allowed":true,"limit_reached":false,
           "primary_window":{"used_percent":25,"limit_window_seconds":18000,"reset_after_seconds":3600,"reset_at":1800000000},
           "secondary_window":{"used_percent":40,"limit_window_seconds":604800,"reset_after_seconds":86400,"reset_at":1800500000}},
         "additional_rate_limits":[]}
        """)
        let entry = NativeUsageFetcher.codexEntry(fromUsage: body)
        let snap = try snapshot(try parse(entry))
        XCTAssertEqual(snap.provider, .codex)
        XCTAssertEqual(snap.source, "native-oauth")
        XCTAssertEqual(snap.planLabel, "Plus")
        XCTAssertEqual(snap.windows.map(\.label), ["Session", "Weekly"])
        XCTAssertEqual(snap.windows[0].remainingFraction ?? -1, 0.75, accuracy: 0.0001)
        XCTAssertEqual(snap.windows[0].resetAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(snap.windows[1].durationSeconds, 604_800)
        // Identifying fields are not carried over.
        let text = String(data: try JSONSerialization.data(withJSONObject: entry!), encoding: .utf8)!
        XCTAssertFalse(text.contains("example.com"))
        XCTAssertFalse(text.contains("acct-123"))
    }

    func testCodexSparkLimitGetsKnownNames() throws {
        let body = json("""
        {"rate_limit":{"primary_window":{"used_percent":10,"limit_window_seconds":18000,"reset_at":1800000000}},
         "additional_rate_limits":[{"limit_name":"GPT-5.3-Codex-Spark","rate_limit":{
            "primary_window":{"used_percent":5,"limit_window_seconds":18000,"reset_at":1800000000},
            "secondary_window":{"used_percent":7,"limit_window_seconds":604800,"reset_at":1800500000}}},
          {"limit_name":"secret-feature-x9","rate_limit":{"primary_window":{"used_percent":1,"limit_window_seconds":3600,"reset_at":1800000000}}}]}
        """)
        let snap = try snapshot(try parse(NativeUsageFetcher.codexEntry(fromUsage: body)))
        XCTAssertEqual(snap.windows.map(\.label), ["Session", "Codex Spark", "Codex Spark Weekly", "1h window"])
    }

    /// Round 12, P1-4: absurd numbers must not trap (that would kill the shared XPC helper).
    func testOutOfRangeNumbersDoNotCrash() throws {
        let body = json(#"{"rate_limit":{"primary_window":{"used_percent":25,"limit_window_seconds":1e30,"reset_at":1e300,"reset_after_seconds":1e300}}}"#)
        let snap = try snapshot(try parse(NativeUsageFetcher.codexEntry(fromUsage: body)))
        XCTAssertNil(snap.windows[0].durationSeconds)
        XCTAssertNil(snap.windows[0].resetAt)
    }

    /// Round 12, P2-9: free text never enters the XPC reply.
    func testExternalNamesAreFilteredInTheHelper() throws {
        let codex = NativeUsageFetcher.codexEntry(fromUsage: json(#"{"plan_type":"me@example.com","rate_limit":{"primary_window":{"used_percent":1}}}"#))
        XCTAssertNil((codex?["usage"] as? [String: Any])?["loginMethod"])
        let agy = NativeUsageFetcher.antigravityEntry(fromReport: json(#"{"groups":[{"name":"x@example.com","buckets":[{"id":"a","remaining_fraction":1}]}]}"#))
        let text = String(data: try JSONSerialization.data(withJSONObject: try XCTUnwrap(agy)), encoding: .utf8)!
        XCTAssertFalse(text.contains("example.com"))
        XCTAssertEqual(NativeUsageFetcher.plainLabel("Gemini Models"), "Gemini Models")
        XCTAssertNil(NativeUsageFetcher.plainLabel("sk-abc123"))
    }

    func testCodexUnknownShapeIsNotASuccess() {
        XCTAssertNil(NativeUsageFetcher.codexEntry(fromUsage: json(#"{"rate_limit":{}}"#)))
        XCTAssertNil(NativeUsageFetcher.codexEntry(fromUsage: json("not json")))
    }

    func testCodexCredentials() {
        func jwt(exp: TimeInterval) -> String {
            let payload = Data(#"{"exp":\#(Int(exp))}"#.utf8).base64EncodedString()
                .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            return "e30.\(payload).sig"
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let valid = json(#"{"auth_mode":"chatgpt","tokens":{"access_token":"\#(jwt(exp: 1_800_000_000 + 3600))","account_id":"acct-1"}}"#)
        XCTAssertEqual(try NativeUsageFetcher.codexCredentials(from: valid, now: now).get().accountID, "acct-1")

        let expired = json(#"{"tokens":{"access_token":"\#(jwt(exp: 1_800_000_000 - 1))"}}"#)
        XCTAssertEqual(NativeUsageFetcher.codexCredentials(from: expired, now: now), .failure(.init(code: .signInExpired)))

        let apiKey = json(#"{"auth_mode":"apikey","OPENAI_API_KEY":"sk-test","tokens":null}"#)
        XCTAssertEqual(NativeUsageFetcher.codexCredentials(from: apiKey, now: now), .failure(.init(code: .apiKeyLogin)))

        XCTAssertEqual(NativeUsageFetcher.codexCredentials(from: json("{}"), now: now), .failure(.init(code: .notSignedIn)))
    }

    // MARK: Claude

    func testClaudeUsageBecomesSessionWeeklyAndSonnet() throws {
        let body = json("""
        {"five_hour":{"utilization":11.0,"resets_at":"2026-12-19T11:50:00+00:00","used_dollars":1},
         "seven_day":{"utilization":5.0,"resets_at":"2026-12-22T07:00:00.123456+00:00"},
         "seven_day_sonnet":{"utilization":2,"resets_at":"2026-12-22T07:00:00Z"},
         "seven_day_opus":null, "extra_usage":{"is_enabled":false}}
        """)
        let snap = try snapshot(try parse(NativeUsageFetcher.claudeEntry(fromUsage: body, plan: "pro")))
        XCTAssertEqual(snap.provider, .claude)
        XCTAssertEqual(snap.planLabel, "Pro")
        XCTAssertEqual(snap.windows.map(\.label), ["Session", "Weekly", "Sonnet Weekly"])
        XCTAssertEqual(snap.windows[0].remainingFraction ?? -1, 0.89, accuracy: 0.0001)
        XCTAssertEqual(snap.windows[0].resetAt, NativeUsageFetcher.parseDate("2026-12-19T11:50:00Z"))
        XCTAssertNotNil(snap.windows[1].resetAt, "fractional seconds with an offset must parse")
    }

    func testClaudeCredentials() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ok = json(#"{"claudeAiOauth":{"accessToken":"tok","refreshToken":"r","expiresAt":\#(Int((1_800_000_000 + 7200) * 1000)),"subscriptionType":"max"}}"#)
        XCTAssertEqual(try NativeUsageFetcher.claudeCredentials(from: ok, now: now).get(), .init(accessToken: "tok", plan: "max"))

        let soon = json(#"{"claudeAiOauth":{"accessToken":"tok","expiresAt":\#(Int((1_800_000_000 + 30) * 1000))}}"#)
        XCTAssertEqual(NativeUsageFetcher.claudeCredentials(from: soon, now: now), .failure(.init(code: .signInExpired)))

        XCTAssertEqual(NativeUsageFetcher.claudeCredentials(from: json(#"{"mcpOAuth":{}}"#), now: now), .failure(.init(code: .notSignedIn)))
    }

    // MARK: Claude renewal

    private func claudeData(expiresIn: TimeInterval, refreshExpiresIn: TimeInterval = 86_400, now: Date) -> Data {
        let access = Int((now.timeIntervalSince1970 + expiresIn) * 1000)
        let refresh = Int((now.timeIntervalSince1970 + refreshExpiresIn) * 1000)
        return json(#"{"claudeAiOauth":{"accessToken":"tok","expiresAt":\#(access),"refreshTokenExpiresAt":\#(refresh)}}"#)
    }

    private func resolve(_ reads: [NativeUsageFetcher.CredentialRead], renewal: NativeUsageFetcher.Renewal,
                         now: Date) -> (Result<NativeUsageFetcher.ClaudeCredentials, NativeUsageFetcher.CodeError>?, Int) {
        var queue = reads
        var renewals = 0
        let result = NativeUsageFetcher.resolveClaudeCredentials(
            now: { now },
            read: { queue.isEmpty ? .missing : queue.removeFirst() },
            renew: { renewals += 1; return renewal })
        return (result, renewals)
    }

    func testValidTokenIsNotRenewed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let (result, renewals) = resolve([.found(claudeData(expiresIn: 3600, now: now))], renewal: .ran, now: now)
        XCTAssertEqual(try result?.get().accessToken, "tok")
        XCTAssertEqual(renewals, 0)
    }

    func testExpiredTokenIsRenewedAndReadAgain() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let (result, renewals) = resolve([.found(claudeData(expiresIn: -10, now: now)),
                                          .found(claudeData(expiresIn: 28_800, now: now))], renewal: .ran, now: now)
        XCTAssertEqual(try result?.get().accessToken, "tok")
        XCTAssertEqual(renewals, 1)
    }

    func testRenewalFailuresKeepTheCache() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expired = NativeUsageFetcher.CredentialRead.found(claudeData(expiresIn: -10, now: now))
        for (renewal, code) in [(NativeUsageFetcher.Renewal.ran, NativeUsageCode.renewFailed),
                                (.coolingDown, .renewFailed), (.timedOut, .timeout)] {
            let (result, _) = resolve([expired, expired], renewal: renewal, now: now)
            XCTAssertEqual(result, .failure(.init(code: code)), "\(renewal)")
        }
    }

    func testSignInNeededWhenRenewalCannotHelp() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expired = NativeUsageFetcher.CredentialRead.found(claudeData(expiresIn: -10, now: now))
        XCTAssertEqual(resolve([expired], renewal: .unavailable, now: now).0, .failure(.init(code: .signInExpired)))
        let dead = NativeUsageFetcher.CredentialRead.found(claudeData(expiresIn: -10, refreshExpiresIn: -1, now: now))
        let (result, renewals) = resolve([dead], renewal: .ran, now: now)
        XCTAssertEqual(result, .failure(.init(code: .signInExpired)))
        XCTAssertEqual(renewals, 0)
        XCTAssertNil(resolve([expired], renewal: .cancelled, now: now).0)
    }

    // MARK: Antigravity

    func testAgyReportBecomesNamedWindow() throws {
        let body = json("""
        {"conversation_id":"c-1","status":"SUCCESS","response":"","command":{"name":"usage","data":{
          "description":"x","groups":[{"name":"Gemini Models","description":"","buckets":[
            {"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.8,"reset_time":"2026-12-26T07:31:42Z"}]}]}}}
        """)
        let snap = try snapshot(try parse(NativeUsageFetcher.antigravityEntry(fromReport: body)))
        XCTAssertEqual(snap.provider, .antigravity)
        XCTAssertEqual(snap.source, "native-cli")
        XCTAssertEqual(snap.windows.count, 1)
        XCTAssertEqual(snap.windows[0].label, "Gemini Models")
        XCTAssertEqual(snap.windows[0].remainingFraction ?? -1, 0.8, accuracy: 0.0001)
        XCTAssertEqual(snap.windows[0].durationSeconds, 604_800)
    }

    func testAgySeveralBucketsAddTheWindowWord() throws {
        let body = json("""
        {"groups":[{"name":"Gemini Models","buckets":[
          {"id":"a","window":"daily","remaining_fraction":1},
          {"id":"b","window":"weekly","remaining_fraction":0.5},
          {"id":"c","window":"weekly","remaining_fraction":0.5,"disabled":true}]}]}
        """)
        let snap = try snapshot(try parse(NativeUsageFetcher.antigravityEntry(fromReport: body)))
        XCTAssertEqual(snap.windows.map(\.label), ["Gemini Models Daily", "Gemini Models Weekly"])
    }

    func testAgyFailureIsNotASuccess() {
        let failed = json(#"{"status":"FAILED","command":{"name":"usage","data":{}},"response":"Not logged in"}"#)
        XCTAssertNil(NativeUsageFetcher.antigravityEntry(fromReport: failed))
        XCTAssertEqual(NativeUsageFetcher.agyFailureCode(failed), .notSignedIn)
        XCTAssertEqual(NativeUsageFetcher.agyFailureCode(json("boom")), .toolFailed)
    }

    // MARK: Errors → app text

    func testNativeErrorCodesBecomeFixedAppText() throws {
        func error(_ code: NativeUsageCode, _ provider: String) throws -> QuotaFetchError {
            let result = try parse(NativeUsageFetcher.errorEntry(provider, source: "native-oauth", code))
            guard case .failure(_, let error) = result else { XCTFail("expected failure"); throw XCTSkip() }
            return error
        }
        XCTAssertEqual(try error(.signInExpired, "claude"), .authRequired("Sign-in expired. Open Claude Code once to renew it"))
        XCTAssertEqual(try error(.notSignedIn, "codex"), .authRequired("Sign in with the Codex CLI (codex login)"))
        XCTAssertEqual(try error(.timeout, "codex"), .timeout)
        XCTAssertEqual(try error(.toolMissing, "antigravity"), .unsupported("Antigravity CLI (agy) is not installed"))
        // authRequired so the old plan limits are dropped (round 12, P1-3).
        if case .authRequired = try error(.apiKeyLogin, "codex") {} else { XCTFail("api key → authRequired") }
        if case .providerFailure = try error(.network, "claude") {} else { XCTFail("network → providerFailure") }
        // An unknown code never surfaces its own text.
        let unknown = try parse(["provider": "codex", "error": ["kind": "native", "code": "user@example.com"]])
        XCTAssertEqual(unknown, .failure(.codex, .providerFailure("Built-in usage check failed")))
    }

    func testHTTPStatusCodes() {
        XCTAssertEqual(NativeUsageFetcher.code(forHTTPStatus: 429), .rateLimited)
        XCTAssertEqual(NativeUsageFetcher.code(forHTTPStatus: 503), .server)
        XCTAssertEqual(NativeUsageFetcher.code(forHTTPStatus: 302), .badResponse)
    }

    // MARK: Runner options used by the built-in source

    func testRunnerPassesEnvironmentAndWorkingDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = CodexBarProcessRunner(requirement: nil, timeout: 20)
        let result = runner.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                arguments: ["-c", "printf '%s|' \"$AGY_CLI_DISABLE_AUTO_UPDATE\"; pwd -P"],
                                environment: ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"],
                                workingDirectory: dir.path)
        XCTAssertEqual(result.status, .completed)
        let out = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let realDir = dir.resolvingSymlinksInPath().path
        XCTAssertTrue(out == "true|\(realDir)" || out == "true|/private\(dir.path)", "got \(out ?? "nil")")
    }

    func testFetcherRejectsUnknownProvider() {
        XCTAssertEqual(NativeUsageFetcher().fetch(providerID: "gemini").status, .invalidRequest)
    }
}
