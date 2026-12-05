import XCTest
@testable import AIControlCenterCore

/// Scriptable provider: each call pops the next scripted result for that provider.
private actor Script {
    var results: [AIProvider: [Result<UsageSnapshot, QuotaFetchError>]] = [:]
    var delays: [AIProvider: Duration] = [:]
    var callCount: [AIProvider: Int] = [:]

    func set(_ provider: AIProvider, _ list: [Result<UsageSnapshot, QuotaFetchError>], delay: Duration = .zero) {
        results[provider] = list
        delays[provider] = delay
    }

    func next(_ provider: AIProvider) -> (Result<UsageSnapshot, QuotaFetchError>, Duration) {
        callCount[provider, default: 0] += 1
        var list = results[provider] ?? []
        let result = list.isEmpty ? .failure(.providerFailure("unscripted")) : list.removeFirst()
        results[provider] = list
        return (result, delays[provider] ?? .zero)
    }

    func calls(_ provider: AIProvider) -> Int { callCount[provider] ?? 0 }
}

private struct ScriptedProvider: QuotaProvider {
    let script: Script
    var isFixture: Bool { false }

    func fetchUsage(for provider: AIProvider) async throws -> UsageSnapshot {
        let (result, delay) = await script.next(provider)
        if delay > .zero { try await Task.sleep(for: delay) }
        return try result.get()
    }
}

private func snap(_ provider: AIProvider, _ remaining: Double, source: String = "oauth") -> UsageSnapshot {
    UsageSnapshot(
        provider: provider, source: source, fetchedAt: Date(),
        windows: [QuotaWindow(id: "primary", label: "Session", remainingFraction: remaining)]
    )
}

@MainActor
final class AIUsageManagerTests: XCTestCase {
    func testAllProvidersSucceed() async {
        let script = Script()
        await script.set(.codex, [.success(snap(.codex, 0.72))])
        await script.set(.claude, [.success(snap(.claude, 0.18))])
        await script.set(.antigravity, [.success(snap(.antigravity, 0.86))])
        let manager = AIUsageManager(source: ScriptedProvider(script: script))

        XCTAssertEqual(manager.state(for: .codex).status, .idle)
        let task = manager.refresh()
        XCTAssertTrue(manager.isRefreshing)
        XCTAssertEqual(manager.state(for: .codex).status, .loading)
        await task.value

        XCTAssertFalse(manager.isRefreshing)
        for provider in AIProvider.allCases {
            XCTAssertEqual(manager.state(for: provider).status, .fresh)
        }
        XCTAssertNotNil(manager.lastSuccessfulRefreshAt)
    }

    func testOneProviderFailureDoesNotAffectOthers() async {
        let script = Script()
        await script.set(.codex, [.success(snap(.codex, 0.72))])
        await script.set(.claude, [.failure(.authRequired(nil))])
        await script.set(.antigravity, [.failure(.cliNotInstalled)], delay: .milliseconds(50))
        let manager = AIUsageManager(source: ScriptedProvider(script: script))

        await manager.refresh().value

        XCTAssertEqual(manager.state(for: .codex).status, .fresh)
        XCTAssertEqual(manager.state(for: .claude).status, .authRequired)
        XCTAssertEqual(manager.state(for: .antigravity).status, .unavailable)
        XCTAssertNil(manager.state(for: .claude).snapshot, "no values may be invented on failure")
    }

    func testFailureAfterSuccessKeepsStaleSnapshot() async {
        let script = Script()
        await script.set(.codex, [.success(snap(.codex, 0.5)), .failure(.timeout)])
        let manager = AIUsageManager(source: ScriptedProvider(script: script), enabledProviders: [.codex])

        await manager.refresh().value
        XCTAssertEqual(manager.state(for: .codex).status, .fresh)
        await manager.refresh().value

        let state = manager.state(for: .codex)
        XCTAssertEqual(state.status, .stale)
        XCTAssertEqual(state.snapshot?.windows.first?.remainingFraction, 0.5)
        XCTAssertEqual(state.lastError, .timeout)
    }

    func testConcurrentRefreshCallsAreCoalesced() async {
        let script = Script()
        await script.set(.codex, [.success(snap(.codex, 0.5)), .success(snap(.codex, 0.4))], delay: .milliseconds(50))
        let manager = AIUsageManager(source: ScriptedProvider(script: script), enabledProviders: [.codex])

        let first = manager.refresh()
        let second = manager.refresh()
        let third = manager.refresh()
        await first.value
        await second.value
        await third.value

        let calls = await script.calls(.codex)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(manager.state(for: .codex).snapshot?.windows.first?.remainingFraction, 0.5)
    }

    func testSourceChangeDropsInFlightResultsAndOldCache() async {
        let oldScript = Script()
        await oldScript.set(.codex, [.success(snap(.codex, 0.9, source: "old")), .success(snap(.codex, 0.1, source: "old-late"))])
        let manager = AIUsageManager(source: ScriptedProvider(script: oldScript), enabledProviders: [.codex])
        await manager.refresh().value
        XCTAssertEqual(manager.state(for: .codex).snapshot?.source, "old")

        // Start a slow refresh on the old source, then switch sources while it is in flight.
        await oldScript.set(.codex, [.success(snap(.codex, 0.1, source: "old-late"))], delay: .milliseconds(80))
        let inFlight = manager.refresh()

        let newScript = Script()
        await newScript.set(.codex, [.success(snap(.codex, 0.6, source: "new"))])
        manager.setSource(ScriptedProvider(script: newScript))
        XCTAssertNil(manager.state(for: .codex).snapshot, "old source cache must not be shown")
        XCTAssertFalse(manager.isRefreshing)

        await inFlight.value
        XCTAssertNil(manager.state(for: .codex).snapshot, "late result from old source must be dropped")

        await manager.refresh().value
        XCTAssertEqual(manager.state(for: .codex).snapshot?.source, "new")
    }

    func testDisablingProviderClearsItsState() async {
        let script = Script()
        await script.set(.codex, [.success(snap(.codex, 0.5))])
        await script.set(.claude, [.success(snap(.claude, 0.5))])
        await script.set(.antigravity, [.success(snap(.antigravity, 0.5))])
        let manager = AIUsageManager(source: ScriptedProvider(script: script))
        await manager.refresh().value

        manager.setEnabledProviders([.antigravity, .codex])
        XCTAssertEqual(manager.enabledProviders, [.codex, .antigravity], "order follows AIProvider.allCases")
        XCTAssertNil(manager.states[.claude])
        XCTAssertNotNil(manager.states[.codex])
    }

    func testMismatchedProviderSnapshotIsRejected() async {
        let script = Script()
        await script.set(.codex, [.success(snap(.claude, 0.5))])
        let manager = AIUsageManager(source: ScriptedProvider(script: script), enabledProviders: [.codex])
        await manager.refresh().value
        XCTAssertNil(manager.state(for: .codex).snapshot)
        XCTAssertEqual(manager.state(for: .codex).status, .error)
    }

    func testShutdownCancelsAndIgnoresLateResults() async {
        let script = Script()
        await script.set(.codex, [.success(snap(.codex, 0.5))], delay: .milliseconds(80))
        let manager = AIUsageManager(source: ScriptedProvider(script: script), enabledProviders: [.codex])
        let task = manager.refresh()
        manager.shutdown()
        await task.value
        XCTAssertNil(manager.state(for: .codex).snapshot)
        XCTAssertFalse(manager.state(for: .codex).isRefreshing)
        XCTAssertFalse(manager.isRefreshing)
    }

    func testAutoRefreshRunsImmediatelyAndStops() async throws {
        let script = Script()
        await script.set(.codex, Array(repeating: .success(snap(.codex, 0.5)), count: 50))
        let manager = AIUsageManager(source: ScriptedProvider(script: script), enabledProviders: [.codex])
        manager.startAutoRefresh(interval: .milliseconds(30))
        XCTAssertTrue(manager.isAutoRefreshing)
        try await Task.sleep(for: .milliseconds(150))
        manager.stopAutoRefresh()
        XCTAssertFalse(manager.isAutoRefreshing)
        let callsAtStop = await script.calls(.codex)
        XCTAssertGreaterThanOrEqual(callsAtStop, 2)
        try await Task.sleep(for: .milliseconds(120))
        let callsLater = await script.calls(.codex)
        XCTAssertLessThanOrEqual(callsLater - callsAtStop, 1, "at most one in-flight cycle may finish after stop")
    }

    func testFixtureProviderIsLabelledAndScenariosBehave() async throws {
        let fixed = Date(timeIntervalSince1970: 1_000_000)
        let normal = FixtureQuotaProvider(scenario: .normal, latency: .zero, now: { fixed })
        XCTAssertTrue(normal.isFixture)
        let codex = try await normal.fetchUsage(for: .codex)
        XCTAssertTrue(codex.isFixture)
        XCTAssertEqual(codex.source, "fixture")

        let mixed = AIUsageManager(source: FixtureQuotaProvider(scenario: .mixedStates, latency: .zero))
        XCTAssertTrue(mixed.isFixtureSource)
        await mixed.refresh().value
        XCTAssertEqual(mixed.state(for: .codex).status, .fresh)
        XCTAssertEqual(mixed.state(for: .claude).status, .authRequired)
        XCTAssertEqual(mixed.state(for: .antigravity).status, .unavailable)
    }
}
