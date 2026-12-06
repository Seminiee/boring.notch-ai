import XCTest
@testable import AIControlCenterCore
@testable import HelperRunner

// Phase 2 (docs/PHASE2_DESIGN.md) — runner rules 1–5, interpreter rules 7–9, manager rule 10.

/// Writes small executable shell scripts into a private temp directory.
private final class ScriptDir {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("p2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func script(_ name: String, _ body: String) throws -> String {
        let path = url.appendingPathComponent(name).path
        try ("#!/bin/bash\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        return path
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

final class CodexBarProcessRunnerTests: XCTestCase {
    private func runner(timeout: TimeInterval = 5, maxStdout: Int = 1 << 20) -> CodexBarProcessRunner {
        CodexBarProcessRunner(requirement: nil, timeout: timeout, maxStdout: maxStdout, killGrace: 0.5, homeDirectory: "/tmp/fakehome")
    }

    func testFixedArgumentsAndMinimalEnvironment() throws {
        let dir = try ScriptDir()
        let path = try dir.script("cli", #"""
        printf '%s|' "$@"; echo
        echo "HOME=$HOME PATH=$PATH NO_COLOR=$NO_COLOR SECRET=${SECRET_TEST_VAR:-unset}"
        """#)
        setenv("SECRET_TEST_VAR", "leak", 1)
        defer { unsetenv("SECRET_TEST_VAR") }
        let result = runner().runUsage(providerID: "claude", customPath: path)
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(result.exitCode, 0)
        let out = String(decoding: result.stdout, as: UTF8.self)
        XCTAssertTrue(out.hasPrefix("usage|--provider|claude|--format|json|--json-only|"), out)
        XCTAssertTrue(out.contains("HOME=/tmp/fakehome"), out)
        XCTAssertTrue(out.contains("PATH=\(CodexBarProcessRunner.searchPath)"), out)
        XCTAssertTrue(out.contains("NO_COLOR=1"), out)
        XCTAssertTrue(out.contains("SECRET=unset"), "app environment must not leak: \(out)")
    }

    func testProviderAllowlist() throws {
        let dir = try ScriptDir()
        let path = try dir.script("cli", "echo should-not-run")
        for bad in ["gemini", "codex --help", "", "claude;rm"] {
            XCTAssertEqual(runner().runUsage(providerID: bad, customPath: path).status, .invalidRequest, bad)
        }
    }

    func testExecutableResolution() throws {
        let dir = try ScriptDir()
        XCTAssertEqual(runner().runUsage(providerID: "codex", customPath: dir.url.path + "/missing").status, .notFound)
        XCTAssertEqual(runner().runUsage(providerID: "codex", customPath: "relative/cli").status, .notFound)
        XCTAssertEqual(runner().runUsage(providerID: "codex", customPath: dir.url.path).status, .notFound, "directory")
        let nonExec = dir.url.appendingPathComponent("plain").path
        try "echo hi".write(toFile: nonExec, atomically: true, encoding: .utf8)
        XCTAssertEqual(runner().runUsage(providerID: "codex", customPath: nonExec).status, .notFound)
    }

    func testExitCodeAndStdoutPassThrough() throws {
        let dir = try ScriptDir()
        let path = try dir.script("cli", #"echo '[{"provider":"codex"}]'; echo "noise" >&2; exit 3"#)
        let result = runner().runUsage(providerID: "codex", customPath: path)
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(result.exitCode, 3)
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "[{\"provider\":\"codex\"}]\n", "stderr is never returned")
    }

    func testTimeoutTerminatesProcess() throws {
        let dir = try ScriptDir()
        let path = try dir.script("cli", "sleep 30")
        let start = Date()
        let result = runner(timeout: 1).runUsage(providerID: "codex", customPath: path)
        XCTAssertEqual(result.status, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testProcessIgnoringSIGTERMIsKilled() throws {
        let dir = try ScriptDir()
        let path = try dir.script("cli", "trap '' TERM; while true; do sleep 0.1; done")
        let start = Date()
        let result = runner(timeout: 1).runUsage(providerID: "codex", customPath: path)
        XCTAssertEqual(result.status, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 6)
    }

    func testOversizedOutputIsRejected() throws {
        let dir = try ScriptDir()
        let path = try dir.script("cli", "head -c 300000 /dev/zero | tr '\\0' 'a'; sleep 5")
        let start = Date()
        let result = runner(timeout: 10, maxStdout: 100_000).runUsage(providerID: "codex", customPath: path)
        XCTAssertEqual(result.status, .outputTooLarge)
        XCTAssertTrue(result.stdout.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "stops early instead of waiting for exit")
    }

    func testLargeStderrDoesNotBlock() throws {
        let dir = try ScriptDir()
        let path = try dir.script("cli", "head -c 500000 /dev/zero >&2; echo done")
        let result = runner().runUsage(providerID: "codex", customPath: path)
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "done\n")
    }

    func testTimeoutAlsoStopsChildProcesses() throws {
        let dir = try ScriptDir()
        let marker = dir.url.appendingPathComponent("child.pid").path
        // A child that would outlive its parent if only the parent were signalled.
        let path = try dir.script("cli", "sleep 30 & echo $! > '\(marker)'; wait")
        // 5 s, not 1 s: macOS may scan a freshly written executable for over a second before it starts.
        let result = runner(timeout: 5).runUsage(providerID: "codex", customPath: path)
        XCTAssertEqual(result.status, .timedOut)
        let childPID = Int32(try String(contentsOfFile: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        XCTAssertGreaterThan(childPID, 0)
        usleep(200_000)
        XCTAssertNotEqual(kill(childPID, 0), 0, "child process must be gone")
        withExtendedLifetime(dir) {}   // keep the temp dir (and the marker file) until here
    }

    func testTildePathIsExpanded() throws {
        let dir = try ScriptDir()
        let path = try dir.script("cli", "echo ok")
        let home = (path as NSString).deletingLastPathComponent
        let runner = CodexBarProcessRunner(requirement: nil, timeout: 5, killGrace: 0.5, homeDirectory: home)
        XCTAssertEqual(runner.runUsage(providerID: "codex", customPath: "~/cli").status, .completed)
    }

    func testSignalIsNotReportedAsExitCode() throws {
        let dir = try ScriptDir()
        let path = try dir.script("cli", "kill -INT $$; sleep 1")
        let result = runner().runUsage(providerID: "codex", customPath: path)
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(result.exitCode, -1, "SIGINT must not look like CodexBar exit code 2")
    }

    func testVersionOnlyReturnsPlainVersionLine() throws {
        let dir = try ScriptDir()
        let good = try dir.script("good", "echo 'CodexBar 0.85.0'")
        let bad = try dir.script("bad", "echo 'CodexBar 0.85.0 at /Users/x/secret'")
        XCTAssertEqual(runner().version(customPath: good), "CodexBar 0.85.0")
        XCTAssertNil(runner().version(customPath: bad))
    }

    func testSignatureRequirement() throws {
        let dir = try ScriptDir()
        let unsigned = try dir.script("cli", "echo hi")
        let strict = CodexBarProcessRunner()   // real team requirement
        XCTAssertFalse(strict.verifySignature(URL(fileURLWithPath: unsigned)))
        XCTAssertEqual(strict.runUsage(providerID: "codex", customPath: unsigned).status, .notFound)
        let real = "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI"
        guard FileManager.default.fileExists(atPath: real) else { throw XCTSkip("CodexBar not installed on this machine") }
        XCTAssertTrue(strict.verifySignature(URL(fileURLWithPath: real)))
        XCTAssertNotNil(strict.resolveExecutable(customPath: nil))
        // Exercises spawn-suspended → verify the RUNNING process → SIGCONT with the real requirement.
        XCTAssertEqual(strict.version(customPath: nil)?.hasPrefix("CodexBar "), true)
    }

    func testStatusRawValuesMatchTheAppMirror() {
        let pairs: [(CodexBarRunStatus, CodexBarRunOutcome)] = [
            (.completed, .completed), (.notFound, .notFound), (.timedOut, .timedOut),
            (.outputTooLarge, .outputTooLarge), (.launchFailed, .launchFailed), (.invalidRequest, .invalidRequest),
            (.cancelled, .cancelled),
        ]
        for (helper, app) in pairs {
            XCTAssertEqual(helper.rawValue, app.rawValue, "\(helper)")
        }
        XCTAssertNil(CodexBarRunOutcome(rawValue: 7), "keep both enums the same size")
    }
}

final class CodexBarResultInterpreterTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testSuccessForRequestedProvider() throws {
        let result = CodexBarResultInterpreter.interpret(provider: .claude, stdout: try fixture("cb085_claude"), exitCode: 0, rawStatus: 0)
        guard case .success(let snapshot) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(snapshot.provider, .claude)
        XCTAssertFalse(snapshot.isFixture)
    }

    func testJSONErrorIsUsedEvenWithNonZeroExit() throws {
        let json = Data(#"[{"provider":"claude","error":{"kind":"provider","code":1,"message":"Not logged in"}}]"#.utf8)
        let result = CodexBarResultInterpreter.interpret(provider: .claude, stdout: json, exitCode: 1, rawStatus: 0)
        guard case .failure(.authRequired) = result else { return XCTFail("\(result)") }
    }

    func testEntryForAnotherProviderOnly() throws {
        let result = CodexBarResultInterpreter.interpret(provider: .codex, stdout: try fixture("cb085_claude"), exitCode: 0, rawStatus: 0)
        guard case .failure(.invalidResponse) = result else { return XCTFail("\(result)") }
    }

    func testExitCodesWithoutJSON() {
        func check(_ exit: Int32, _ stdout: String, _ expected: (QuotaFetchError) -> Bool) {
            let r = CodexBarResultInterpreter.interpret(provider: .codex, stdout: Data(stdout.utf8), exitCode: exit, rawStatus: 0)
            guard case .failure(let e) = r, expected(e) else { return XCTFail("exit \(exit): \(r)") }
        }
        check(2, "") { if case .unsupported = $0 { return true }; return false }
        check(4, "") { $0 == .timeout }
        check(3, "garbage") { if case .invalidResponse = $0 { return true }; return false }
        check(0, "") { if case .invalidResponse = $0 { return true }; return false }
    }

    func testHelperStatuses() {
        func status(_ raw: Int) -> QuotaFetchError? {
            if case .failure(let e) = CodexBarResultInterpreter.interpret(provider: .codex, stdout: Data(), exitCode: -1, rawStatus: raw) { return e }
            return nil
        }
        XCTAssertEqual(status(1), .cliNotInstalled)
        XCTAssertEqual(status(2), .timeout)
        if case .invalidResponse? = status(3) {} else { XCTFail() }
        if case .providerFailure? = status(4) {} else { XCTFail() }
        if case .invalidResponse? = status(5) {} else { XCTFail() }
        XCTAssertEqual(status(6), .cancelled)
        if case .invalidResponse? = status(99) {} else { XCTFail() }
    }

    func testProviderIDs() {
        XCTAssertEqual(AIProvider.allCases.map(CodexBarResultInterpreter.providerID(for:)), ["codex", "claude", "antigravity"])
        XCTAssertTrue(Set(AIProvider.allCases.map(CodexBarResultInterpreter.providerID(for:))).isSubset(of: CodexBarProcessRunner.allowedProviders))
    }
}

private actor CountingProvider: QuotaProvider {
    nonisolated var isFixture: Bool { false }
    var calls: [AIProvider: Int] = [:]
    let failures: [AIProvider: QuotaFetchError]
    init(failures: [AIProvider: QuotaFetchError]) { self.failures = failures }
    func fetchUsage(for provider: AIProvider) async throws -> UsageSnapshot {
        calls[provider, default: 0] += 1
        if let error = failures[provider] { throw error }
        return UsageSnapshot(provider: provider, source: "oauth", fetchedAt: Date(),
                             windows: [QuotaWindow(id: "primary", label: "Session", remainingFraction: 0.5)])
    }
    func count(_ p: AIProvider) -> Int { calls[p] ?? 0 }
}

@MainActor
final class QuietPeriodTests: XCTestCase {
    func testAutomaticRefreshSkipsSignInAndMissingToolProvidersForAnHour() async {
        var clock = Date(timeIntervalSince1970: 10_000)
        let provider = CountingProvider(failures: [.claude: .authRequired(nil), .antigravity: .cliNotInstalled])
        let manager = AIUsageManager(source: provider, now: { clock })

        await manager.refresh(manual: false).value          // first attempt for everyone
        clock = clock.addingTimeInterval(15 * 60)
        await manager.refresh(manual: false).value          // auto: claude/antigravity skipped
        var claude = await provider.count(.claude)
        let codex = await provider.count(.codex)
        XCTAssertEqual(claude, 1)
        XCTAssertEqual(codex, 2)

        await manager.refresh(manual: true).value           // manual: everyone
        claude = await provider.count(.claude)
        XCTAssertEqual(claude, 2)

        clock = clock.addingTimeInterval(61 * 60)
        await manager.refresh(manual: false).value          // quiet period over
        claude = await provider.count(.claude)
        let antigravity = await provider.count(.antigravity)
        XCTAssertEqual(claude, 3)
        XCTAssertEqual(antigravity, 3)
    }

    func testNotAvailableIsAlsoQuiet() async {
        var clock = Date(timeIntervalSince1970: 10_000)
        let provider = CountingProvider(failures: [.codex: .unsupported("Not available")])
        let manager = AIUsageManager(source: provider, enabledProviders: [.codex], now: { clock })
        await manager.refresh(manual: false).value
        clock = clock.addingTimeInterval(15 * 60)
        await manager.refresh(manual: false).value
        let codex = await provider.count(.codex)
        XCTAssertEqual(codex, 1)
    }

    func testOtherErrorsAreRetriedAutomatically() async {
        var clock = Date(timeIntervalSince1970: 10_000)
        let provider = CountingProvider(failures: [.codex: .timeout])
        let manager = AIUsageManager(source: provider, enabledProviders: [.codex], now: { clock })
        await manager.refresh(manual: false).value
        clock = clock.addingTimeInterval(15 * 60)
        await manager.refresh(manual: false).value
        let codex = await provider.count(.codex)
        XCTAssertEqual(codex, 2)
    }
}
