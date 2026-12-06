import XCTest
@testable import AIControlCenterCore
@testable import HelperRunner

/// Regression tests for app findings of Codex review round 6 (docs/REVIEW_HANDOFF.md §8).

private actor SpyProvider: QuotaProvider {
    nonisolated var isFixture: Bool { false }
    private var queue: [Result<UsageSnapshot, QuotaFetchError>]
    private(set) var fetches = 0
    private let delay: Duration
    nonisolated let cancelCounter = CancelCounter()
    init(_ queue: [Result<UsageSnapshot, QuotaFetchError>], delay: Duration = .zero) {
        self.queue = queue
        self.delay = delay
    }
    func fetchUsage(for provider: AIProvider) async throws -> UsageSnapshot {
        fetches += 1
        if delay > .zero { try await Task.sleep(for: delay) }
        return try (queue.isEmpty ? .failure(.providerFailure("unscripted")) : queue.removeFirst()).get()
    }
    nonisolated func cancelAll() { cancelCounter.increment() }
}

private final class CancelCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

private func snap(_ remaining: Double) -> UsageSnapshot {
    UsageSnapshot(provider: .codex, source: "oauth", fetchedAt: Date(),
                  windows: [QuotaWindow(id: "primary", label: "Session", remainingFraction: remaining)])
}

@MainActor
final class ConsentAndAccountTests: XCTestCase {
    func testNothingIsFetchedWithoutConsent() async {
        let provider = SpyProvider([.success(snap(0.5))])
        let manager = AIUsageManager(source: provider, enabledProviders: [.codex])
        manager.fetchingAllowed = false
        await manager.refresh().value
        await manager.refresh(manual: false).value
        let fetches = await provider.fetches
        XCTAssertEqual(fetches, 0)
        XCTAssertEqual(manager.state(for: .codex).status, .idle)

        manager.fetchingAllowed = true
        await manager.refresh().value
        XCTAssertEqual(manager.state(for: .codex).status, .fresh)
    }

    func testWithdrawingConsentStopsHelperWork() async throws {
        let provider = SpyProvider([.success(snap(0.5))], delay: .milliseconds(300))
        let manager = AIUsageManager(source: provider, enabledProviders: [.codex])
        let task = manager.refresh()
        try await Task.sleep(for: .milliseconds(50))
        manager.fetchingAllowed = false
        XCTAssertEqual(provider.cancelCounter.count, 1, "in-flight external runs are cancelled")
        await task.value
        XCTAssertNil(manager.state(for: .codex).snapshot, "late result is dropped")
    }

    func testSourceChangeCancelsHelperWorkOnlyWhenSomethingIsRunning() async {
        let idle = SpyProvider([])
        let manager = AIUsageManager(source: idle, enabledProviders: [.codex])
        manager.setSource(SpyProvider([]))
        XCTAssertEqual(idle.cancelCounter.count, 0)
    }

    func testSignOutHidesPreviousAccountValues() async {
        // Review round 6, P1-5: after sign-out / account switch, A's numbers must not stay visible.
        let provider = SpyProvider([.success(snap(0.42)), .failure(.authRequired(nil))])
        let manager = AIUsageManager(source: provider, enabledProviders: [.codex])
        await manager.refresh().value
        XCTAssertEqual(manager.state(for: .codex).status, .fresh)
        await manager.refresh().value
        let state = manager.state(for: .codex)
        XCTAssertNil(state.snapshot)
        XCTAssertEqual(state.status, .authRequired)
        XCTAssertNil(manager.lastSuccessfulRefreshAt)
    }

    func testOtherFailuresStillKeepStaleValues() async {
        let provider = SpyProvider([.success(snap(0.42)), .failure(.timeout)])
        let manager = AIUsageManager(source: provider, enabledProviders: [.codex])
        await manager.refresh().value
        await manager.refresh().value
        XCTAssertEqual(manager.state(for: .codex).status, .stale)
        XCTAssertEqual(manager.state(for: .codex).snapshot?.windows.first?.remainingFraction, 0.42)
    }
}

final class KnownVocabularyLabelTests: XCTestCase {
    func testLettersOnlySecretsAreRejected() throws {
        // Review round 6, P1-3: right shape, but not a word CodexBar uses.
        for label in ["abcdefXYZ", "Hunter", "Pro abcdef", "Gemini Xyzzy", "Session-Foo"] {
            XCTAssertNil(CodexBarUsageParser.plainDisplayText(label, maxLength: 32), label)
        }
        let json = #"[{"provider":"codex","rateWindowLabels":{"primary":"abcdefXYZ"},"usage":{"loginMethod":"secretword","primary":{"usedPercent":1,"windowMinutes":300}}}]"#
        guard case .snapshot(let snapshot)? = try CodexBarUsageParser.parse(Data(json.utf8)).first else { return XCTFail() }
        XCTAssertEqual(snapshot.windows[0].label, "Session")
        XCTAssertNil(snapshot.planLabel)
    }

    func testKnownLabelsAndPlansPass() {
        for label in ["Session", "Weekly", "Gemini Models", "Gemini weekly", "Sonnet", "Opus 4.5",
                      "Gemini 2.5 Pro", "Gemini 2.5 Flash-Lite", "Pro (beta)", "Pro-Max", "Plus", "Max", "Team"] {
            XCTAssertEqual(CodexBarUsageParser.plainDisplayText(label, maxLength: 32), label)
        }
    }

    func testUsageWithoutAnyWindowKeyIsAFailure() throws {
        // Review round 6, P2: unknown structure must not wipe cached values as an empty success.
        let json = #"[{"provider":"codex","usage":{"main":{"usedPercent":1}}}]"#
        guard case .failure(.codex, .invalidResponse)? = try CodexBarUsageParser.parse(Data(json.utf8)).first else {
            return XCTFail()
        }
    }
}

final class HelperCancelTests: XCTestCase {
    func testCancelAllStopsARunningCLI() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("r6-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("cli").path
        try "#!/bin/bash\nsleep 30\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)

        let runner = CodexBarProcessRunner(requirement: nil, timeout: 20, killGrace: 0.5, homeDirectory: "/tmp")
        let done = expectation(description: "run finished")
        var status: CodexBarRunStatus?
        DispatchQueue.global().async {
            status = runner.runUsage(providerID: "codex", customPath: path).status
            done.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.5)
        let start = Date()
        runner.cancelAll()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(status, .cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testCancelKillsChildrenEvenIfTheLeaderExitsFirst() throws {
        // Review round 9: leader obeys SIGTERM, child ignores it → the child must still be killed.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("r9-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = dir.appendingPathComponent("child.pid").path
        let path = dir.appendingPathComponent("cli").path
        // The child writes its own pid only AFTER installing the trap, so the signal is sent to a
        // child that really ignores SIGTERM.
        // (bash 3.2 on macOS has no $BASHPID: the ignored SIGTERM survives exec, so the child execs
        // sh to write its own pid, then execs sleep under the same pid.)
        try "#!/bin/bash\n(trap '' TERM; exec /bin/sh -c \"echo \\$\\$ > '\(marker)'; exec sleep 30\") &\nwait\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        let runner = CodexBarProcessRunner(requirement: nil, timeout: 20, killGrace: 0.5, homeDirectory: "/tmp")
        let done = expectation(description: "run finished")
        var status: CodexBarRunStatus?
        DispatchQueue.global().async {
            status = runner.runUsage(providerID: "codex", customPath: path).status
            done.fulfill()
        }
        // Wait until the script is running (macOS may delay a fresh executable).
        let deadline = Date().addingTimeInterval(10)
        var childPID: Int32 = 0
        while childPID == 0 && Date() < deadline {   // wait until the pid is fully written
            childPID = Int32((try? String(contentsOfFile: marker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
            if childPID == 0 { usleep(50_000) }
        }
        XCTAssertGreaterThan(childPID, 0)
        runner.cancelAll()
        wait(for: [done], timeout: 8)
        XCTAssertEqual(status, .cancelled)
        usleep(200_000)
        XCTAssertNotEqual(kill(childPID, 0), 0, "child that ignored SIGTERM must be gone")
    }

    func testNoLeftoverChildAfterANormalExit() throws {
        // Review round 11: leader prints and exits; a child that ignores SIGTERM keeps stdout open.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("r11-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = dir.appendingPathComponent("child.pid").path
        let path = dir.appendingPathComponent("cli").path
        try "#!/bin/bash\n(trap '' TERM; exec /bin/sh -c \"echo \\$\\$ > '\(marker)'; exec sleep 30\") &\nwhile [ ! -s '\(marker)' ]; do sleep 0.05; done\necho done\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        let runner = CodexBarProcessRunner(requirement: nil, timeout: 20, killGrace: 0.5, homeDirectory: "/tmp")
        let result = runner.runUsage(providerID: "codex", customPath: path)
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "done\n")
        let childPID = Int32((try String(contentsOfFile: marker, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        XCTAssertGreaterThan(childPID, 0)
        usleep(200_000)
        XCTAssertNotEqual(kill(childPID, 0), 0, "nothing from a finished run may keep running")
    }

    func testTimeoutWordingIsNotTakenForSignIn() {
        XCTAssertEqual(CodexBarUsageParser.classifyError(["kind": "provider", "message": "OAuth endpoint timed out"]), .timeout)
        XCTAssertEqual(CodexBarUsageParser.classifyError(["kind": "provider", "message": "Not logged in"]), .authRequired(nil))
    }

    func testCancelOnlyAffectsOlderEpochs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("r6e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("cli").path
        try "#!/bin/bash\necho ok\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        let runner = CodexBarProcessRunner(requirement: nil, timeout: 10, killGrace: 0.5, homeDirectory: "/tmp")

        runner.cancel(before: 5)
        // A request made before the cancel (epoch 4) is stopped even though it had not started yet.
        XCTAssertEqual(runner.runUsage(providerID: "codex", customPath: path, epoch: 4).status, .cancelled)
        // A newer request (epoch 5) is not affected by that cancel, even if the cancel arrived first.
        let newer = runner.runUsage(providerID: "codex", customPath: path, epoch: 5)
        XCTAssertEqual(newer.status, .completed)
        XCTAssertEqual(String(decoding: newer.stdout, as: UTF8.self), "ok\n")
    }
}
