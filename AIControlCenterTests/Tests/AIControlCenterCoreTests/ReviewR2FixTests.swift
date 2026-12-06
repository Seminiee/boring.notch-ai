import XCTest
@testable import AIControlCenterCore

/// Regression tests for findings from Codex review round 2 (docs/REVIEW_HANDOFF.md §8).
final class MalformedWindowTests: XCTestCase {
    func testMalformedWindowFailsTheProviderInsteadOfReturningEmptySnapshot() throws {
        let json = #"[{"provider":"codex","usage":{"primary":"invalid"}}]"#
        let results = try CodexBarUsageParser.parse(Data(json.utf8))
        guard case .failure(.codex, .invalidResponse)? = results.first else { return XCTFail("\(results)") }
    }

    func testMalformedExtraWindowFailsTheProvider() throws {
        let json = #"[{"provider":"antigravity","usage":{"primary":null,"extraRateWindows":[{"title":"x","window":"bad"}]}}]"#
        let results = try CodexBarUsageParser.parse(Data(json.utf8))
        guard case .failure(.antigravity, .invalidResponse)? = results.first else { return XCTFail("\(results)") }
    }

    func testNullWindowsAreStillFine() throws {
        let json = #"[{"provider":"codex","usage":{"primary":null,"secondary":null,"tertiary":null}}]"#
        let results = try CodexBarUsageParser.parse(Data(json.utf8))
        guard case .snapshot(let snapshot)? = results.first else { return XCTFail("\(results)") }
        XCTAssertTrue(snapshot.windows.isEmpty)
    }

    func testExternalLabelsAreSanitizedAndCapped() throws {
        let long = String(repeating: "L", count: 10) + " someone@example.com " + String(repeating: "x", count: 60)
        let json = "[{\"provider\":\"codex\",\"rateWindowLabels\":{\"primary\":\"\(long)\"},\"usage\":{\"primary\":{\"usedPercent\":1}}}]"
        let results = try CodexBarUsageParser.parse(Data(json.utf8))
        guard case .snapshot(let snapshot)? = results.first else { return XCTFail("\(results)") }
        XCTAssertFalse(snapshot.windows[0].label.contains("@"))
        XCTAssertLessThanOrEqual(snapshot.windows[0].label.count, 40)
    }
}

private actor QueueProvider: QuotaProvider {
    nonisolated var isFixture: Bool { false }
    private var queues: [AIProvider: [Result<UsageSnapshot, QuotaFetchError>]]
    init(_ queues: [AIProvider: [Result<UsageSnapshot, QuotaFetchError>]]) { self.queues = queues }
    func fetchUsage(for provider: AIProvider) async throws -> UsageSnapshot {
        var queue = queues[provider] ?? []
        let next = queue.isEmpty ? Result.failure(QuotaFetchError.providerFailure("unscripted")) : queue.removeFirst()
        queues[provider] = queue
        return try next.get()
    }
}

@MainActor
final class LastSyncedTimeTests: XCTestCase {
    private func snap(_ provider: AIProvider) -> UsageSnapshot {
        UsageSnapshot(provider: provider, source: "oauth", fetchedAt: Date(),
                      windows: [QuotaWindow(id: "primary", label: "Session", remainingFraction: 0.5)])
    }

    func testDisablingTheOnlySuccessfulProviderClearsSyncedTime() async {
        // Review round 2, new P2-2: "Partial failure" → only Codex succeeds → disable Codex → refresh.
        let provider = QueueProvider([
            .codex: [.success(snap(.codex))],
            .claude: [.failure(.authRequired(nil)), .failure(.authRequired(nil))],
            .antigravity: [.failure(.cliNotInstalled), .failure(.cliNotInstalled)],
        ])
        let manager = AIUsageManager(source: provider, now: { Date(timeIntervalSince1970: 100) })
        await manager.refresh().value
        XCTAssertEqual(manager.lastSuccessfulRefreshAt, Date(timeIntervalSince1970: 100))

        manager.setEnabledProviders([.claude, .antigravity])
        XCTAssertNil(manager.lastSuccessfulRefreshAt)
        await manager.refresh().value
        XCTAssertNil(manager.lastSuccessfulRefreshAt, "no visible card has ever synced")
    }

    func testMalformedResponseKeepsCachedSnapshot() async throws {
        // Review round 2, new P2-3: a malformed response must not replace good cached data.
        let good = snap(.codex)
        let malformed = try CodexBarUsageParser.parse(Data(#"[{"provider":"codex","usage":{"primary":"invalid"}}]"#.utf8))
        guard case .failure(_, let error)? = malformed.first else { return XCTFail("\(malformed)") }
        let provider = QueueProvider([.codex: [.success(good), .failure(error)]])
        let manager = AIUsageManager(source: provider, enabledProviders: [.codex])
        await manager.refresh().value
        await manager.refresh().value
        let state = manager.state(for: .codex)
        XCTAssertEqual(state.status, .stale)
        XCTAssertEqual(state.snapshot, good)
    }
}
