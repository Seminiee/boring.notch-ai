import Combine
import XCTest
@testable import AIControlCenterCore

/// Regression tests for findings from Codex review round 1 (docs/REVIEW_HANDOFF.md §8).
final class UsageTextSanitizerTests: XCTestCase {
    func testRedactsEmailPathsAndSecrets() {
        let raw = """
        Auth failed for jane.doe+ai@example.com at /Users/jane/.config/codexbar/config.json
        token=abc123 Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig sk-ant-oat01-ABCDEFGHIJKLMNOP
        """
        let clean = UsageTextSanitizer.sanitize(raw)
        XCTAssertFalse(clean.contains("@"), clean)
        XCTAssertFalse(clean.contains("jane"), clean)
        XCTAssertFalse(clean.contains("abc123"), clean)
        XCTAssertFalse(clean.contains("eyJhbGci"), clean)
        XCTAssertFalse(clean.contains("ABCDEFGHIJKLMNOP"), clean)
        XCTAssertFalse(clean.contains("\n"), "must be single line")
        XCTAssertTrue(clean.contains("<email>"), clean)
        XCTAssertTrue(clean.contains("~/.config/codexbar"), clean)
    }

    func testKeepsOrdinaryMessagesAndLimitsLength() {
        let ordinary = "Not logged in to Gemini. Run 'gemini' in Terminal to authenticate."
        XCTAssertEqual(UsageTextSanitizer.sanitize(ordinary), ordinary)
        let long = String(repeating: "word ", count: 100)
        let clean = UsageTextSanitizer.sanitize(long)
        XCTAssertEqual(clean.count, UsageTextSanitizer.maxLength)
        XCTAssertTrue(clean.hasSuffix("…"))
    }

    func testParserNeverStoresProviderErrorText() throws {
        // Review round 2, P1-2: the JSON-quoted secret below slipped past the old regex.
        let cases = [
            #"Request failed: {"access_token":"fixture123"}"#,
            "Session expired for someone@example.com (sessionKey=sk-ant-sid01-SECRETSECRETSECRET)",
            "boom at /Users/jane/private/file.json",
        ]
        for message in cases {
            let payload: [[String: Any]] = [["provider": "claude", "error": ["kind": "provider", "code": 1, "message": message]]]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let results = try CodexBarUsageParser.parse(data)
            guard case .failure(.claude, let error)? = results.first else { return XCTFail("\(results)") }
            let stored = String(describing: error)
            for secret in ["fixture123", "someone@example.com", "SECRETSECRET", "jane"] {
                XCTAssertFalse(stored.contains(secret), "\(secret) leaked: \(stored)")
            }
        }
    }

    func testArgsErrorTextIsFixed() {
        let json = #"[{"provider":"cli","error":{"kind":"args","code":1,"message":"bad flag near /Users/jane/secret"}}]"#
        XCTAssertThrowsError(try CodexBarUsageParser.parse(Data(json.utf8))) { error in
            XCTAssertEqual(error as? QuotaFetchError, .invalidResponse("CodexBar rejected the command arguments"))
        }
    }

    func testJSONQuotedSecretsAreRedactedBySanitizerToo() {
        XCTAssertFalse(UsageTextSanitizer.sanitize(#"{"access_token":"fixture123"}"#).contains("fixture123"))
    }

    func testQuotaFetchErrorSanitized() {
        XCTAssertEqual(QuotaFetchError.providerFailure("x@y.com").sanitized, .providerFailure("<email>"))
        XCTAssertEqual(QuotaFetchError.timeout.sanitized, .timeout)
    }
}

private actor SequenceProvider: QuotaProvider {
    nonisolated var isFixture: Bool { false }
    private var results: [Result<UsageSnapshot, QuotaFetchError>]
    init(_ results: [Result<UsageSnapshot, QuotaFetchError>]) { self.results = results }
    func fetchUsage(for provider: AIProvider) async throws -> UsageSnapshot {
        try results.removeFirst().get()
    }
}

@MainActor
final class CancelledRefreshTests: XCTestCase {
    func testCancelledResultDoesNotPromoteStaleDataOrMoveSyncTime() async {
        var clock = Date(timeIntervalSince1970: 1_000)
        let snapshot = UsageSnapshot(provider: .codex, source: "oauth", fetchedAt: clock,
                                     windows: [QuotaWindow(id: "primary", label: "Session", remainingFraction: 0.5)])
        let provider = SequenceProvider([.success(snapshot), .failure(.timeout), .failure(.cancelled)])
        let manager = AIUsageManager(source: provider, enabledProviders: [.codex], now: { clock })

        await manager.refresh().value
        XCTAssertEqual(manager.lastSuccessfulRefreshAt, Date(timeIntervalSince1970: 1_000))

        clock = Date(timeIntervalSince1970: 2_000)
        await manager.refresh().value
        XCTAssertEqual(manager.state(for: .codex).status, .stale)

        clock = Date(timeIntervalSince1970: 3_000)
        await manager.refresh().value
        let state = manager.state(for: .codex)
        XCTAssertEqual(state.status, .stale, "a cancelled attempt must not turn stale data fresh")
        XCTAssertEqual(state.lastError, .timeout, "the previous real error is kept")
        XCTAssertEqual(manager.lastSuccessfulRefreshAt, Date(timeIntervalSince1970: 1_000),
                       "failed or cancelled cycles must not move the last-synced time")
    }

    func testStoredErrorsAreSanitized() async {
        let provider = SequenceProvider([.failure(.providerFailure("boom for a@b.com"))])
        let manager = AIUsageManager(source: provider, enabledProviders: [.codex])
        await manager.refresh().value
        XCTAssertEqual(manager.state(for: .codex).lastError, .providerFailure("boom for <email>"))
    }
}

@MainActor
final class SettingsRouterTests: XCTestCase {
    func testRequestIsConsumedExactlyOnce() {
        let router = SettingsRouter()
        var received = 0
        let cancellable = router.requests.sink { _ in
            received += 1
            XCTAssertEqual(router.consumePendingTab(), "AI")
        }
        router.request("AI")
        XCTAssertEqual(received, 1)
        XCTAssertNil(router.consumePendingTab(), "a consumed request must not be replayed")
        cancellable.cancel()
    }

    func testRequestBeforeAnySubscriberIsPickedUpLater() {
        let router = SettingsRouter()
        router.request("AI")
        XCTAssertEqual(router.consumePendingTab(), "AI")
        XCTAssertNil(router.consumePendingTab())
    }
}
