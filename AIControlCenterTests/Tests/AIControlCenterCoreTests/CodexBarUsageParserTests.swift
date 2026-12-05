import XCTest
@testable import AIControlCenterCore

final class CodexBarUsageParserTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private func onlySnapshot(_ name: String) throws -> UsageSnapshot {
        let results = try CodexBarUsageParser.parse(fixture(name))
        XCTAssertEqual(results.count, 1)
        guard case .snapshot(let snapshot)? = results.first else {
            XCTFail("Expected snapshot, got \(results)")
            throw XCTSkip()
        }
        return snapshot
    }

    func testCodexDocSample() throws {
        let snapshot = try onlySnapshot("codex_doc_sample")
        XCTAssertEqual(snapshot.provider, .codex)
        XCTAssertEqual(snapshot.source, "oauth")
        XCTAssertEqual(snapshot.planLabel, "Plus")
        XCTAssertFalse(snapshot.isFixture)
        XCTAssertEqual(snapshot.windows.map(\.id), ["primary", "secondary"], "null tertiary must be skipped")
        XCTAssertEqual(snapshot.windows.map(\.label), ["Session", "Weekly"])
        XCTAssertEqual(try XCTUnwrap(snapshot.windows[0].remainingFraction), 0.72, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(snapshot.windows[1].remainingFraction), 0.41, accuracy: 1e-9)
        XCTAssertEqual(snapshot.windows[0].durationSeconds, 18_000)
        XCTAssertEqual(snapshot.windows[0].resetAt, CodexBarUsageParser.parseDate("2026-12-05T10:32:00Z"))
        XCTAssertNotNil(snapshot.windows[1].resetAt, "fractional-second timestamps must parse")
        XCTAssertEqual(snapshot.fetchedAt, CodexBarUsageParser.parseDate("2026-12-05T08:18:00Z"))
    }

    func testIdentifyingFieldsAreNotSurfaced() throws {
        let snapshot = try onlySnapshot("codex_doc_sample")
        XCTAssertNil(snapshot.accountLabel)
        XCTAssertFalse(String(describing: snapshot).contains("@"), "e-mail must not leak into the model")
    }

    func testMultipleWindowsWithDifferentResetsAndLabels() throws {
        let snapshot = try onlySnapshot("claude_three_windows")
        XCTAssertEqual(snapshot.windows.map(\.label), ["Session", "Weekly", "Sonnet"])
        XCTAssertNil(snapshot.windows[2].modelLabel, "CodexBar labels are display names, not model ids")
        XCTAssertEqual(Set(snapshot.windows.compactMap(\.resetAt)).count, 3)
        XCTAssertEqual(try XCTUnwrap(snapshot.windows[0].remainingFraction), 0.18, accuracy: 1e-9)
    }

    func testEdgePercentagesAndBadTimestamp() throws {
        let snapshot = try onlySnapshot("edge_percentages")
        XCTAssertEqual(snapshot.windows[0].remainingFraction, 0, "100% used → 0 remaining, not nil")
        XCTAssertEqual(snapshot.windows[1].remainingFraction, 1)
        XCTAssertNil(snapshot.windows[1].resetAt)
        XCTAssertEqual(try XCTUnwrap(snapshot.windows[2].remainingFraction), 0.2, accuracy: 1e-9)
        XCTAssertNil(snapshot.windows[2].resetAt, "invalid timestamp → unknown, not a crash")
        XCTAssertEqual(snapshot.windows.map(\.label), ["Daily", "1h window", "Session"])
    }

    func testOutOfRangeAndNonNumericValuesBecomeNA() throws {
        let snapshot = try onlySnapshot("invalid_values")
        XCTAssertEqual(snapshot.windows.count, 3)
        XCTAssertTrue(snapshot.windows.allSatisfy { $0.remainingFraction == nil })
        XCTAssertEqual(snapshot.windows[2].label, "Additional")
    }

    func testRemainingFractionValidation() {
        XCTAssertNil(CodexBarUsageParser.remainingFraction(fromUsedPercent: .nan))
        XCTAssertNil(CodexBarUsageParser.remainingFraction(fromUsedPercent: .infinity))
        XCTAssertNil(CodexBarUsageParser.remainingFraction(fromUsedPercent: -0.01))
        XCTAssertNil(CodexBarUsageParser.remainingFraction(fromUsedPercent: 100.01))
        XCTAssertEqual(CodexBarUsageParser.remainingFraction(fromUsedPercent: 82), 0.18)
        XCTAssertEqual(CodexBarUsageParser.remainingFraction(fromUsedPercent: 80), 0.2)
    }

    func testArrayWithPartialFailuresAndUnknownProvider() throws {
        let results = try CodexBarUsageParser.parse(fixture("unverified-multi_provider_array"))
        XCTAssertEqual(results.map(\.provider), [.codex, .claude, .antigravity], "unknown providers are skipped")
        guard case .snapshot = results[0] else { return XCTFail("codex should succeed") }
        guard case .failure(_, .authRequired) = results[1] else { return XCTFail("claude should need auth: \(results[1])") }
        guard case .failure(_, .providerFailure(let msg)) = results[2] else { return XCTFail("antigravity should fail: \(results[2])") }
        XCTAssertEqual(msg, "Quota endpoint returned 500")
    }

    func testMalformedJSONThrows() throws {
        XCTAssertThrowsError(try CodexBarUsageParser.parse(fixture("malformed_truncated"))) { error in
            guard case QuotaFetchError.invalidResponse = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try CodexBarUsageParser.parse(Data("42".utf8)))
        XCTAssertThrowsError(try CodexBarUsageParser.parse(Data(#"{"usage":{}}"#.utf8)), "missing provider")
    }

    func testMissingUsageIsPerProviderFailure() throws {
        let results = try CodexBarUsageParser.parse(fixture("missing_usage"))
        guard case .failure(.claude, .invalidResponse)? = results.first else { return XCTFail("\(results)") }
    }

    func testDefaultLabels() {
        XCTAssertEqual(CodexBarUsageParser.defaultLabel(id: "primary", minutes: 300), "Session")
        XCTAssertEqual(CodexBarUsageParser.defaultLabel(id: "secondary", minutes: 10080), "Weekly")
        XCTAssertEqual(CodexBarUsageParser.defaultLabel(id: "tertiary", minutes: 2880), "2d window")
        XCTAssertEqual(CodexBarUsageParser.defaultLabel(id: "tertiary", minutes: 45), "45m window")
        XCTAssertEqual(CodexBarUsageParser.defaultLabel(id: "primary", minutes: nil), "Primary")
    }

    // MARK: - CodexBar 0.85.0 shape (synthetic values, real structure)

    func testCB085CodexArrayWithEntryLevelLabels() throws {
        let snapshot = try onlySnapshot("cb085_codex")
        XCTAssertEqual(snapshot.provider, .codex)
        XCTAssertEqual(snapshot.source, "oauth")
        XCTAssertEqual(snapshot.planLabel, "Plus")
        XCTAssertEqual(snapshot.windows.map(\.label), ["Session", "Weekly"])
        XCTAssertEqual(try XCTUnwrap(snapshot.windows[0].remainingFraction), 0.72, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(snapshot.windows[1].remainingFraction), 0.43, accuracy: 1e-9)
        XCTAssertEqual(snapshot.windows[1].resetAt, CodexBarUsageParser.parseDate("2026-12-10T07:45:00Z"))
        XCTAssertNil(snapshot.accountLabel)
        XCTAssertFalse(String(describing: snapshot).contains("@"))
    }

    func testCB085Claude() throws {
        let snapshot = try onlySnapshot("cb085_claude")
        XCTAssertEqual(snapshot.source, "claude")
        XCTAssertEqual(snapshot.planLabel, "Pro")
        XCTAssertEqual(snapshot.windows.map(\.label), ["Session", "Weekly"])
        XCTAssertEqual(try XCTUnwrap(snapshot.windows[0].remainingFraction), 0.18, accuracy: 1e-9)
    }

    func testCB085GeminiEntryIsIgnoredButItsErrorShapeClassifiesAsAuth() throws {
        // Gemini CLI was discontinued for consumers (June 2026), so `gemini` is not an AIProvider.
        XCTAssertEqual(try CodexBarUsageParser.parse(fixture("cb085_gemini_not_logged_in")), [])
        // The real 0.85.0 error object still serves as the reference for auth classification.
        let error: [String: Any] = ["kind": "provider", "code": 1, "message": "Not logged in to Gemini. Run 'gemini' in Terminal to authenticate."]
        XCTAssertEqual(CodexBarUsageParser.classifyError(error), .authRequired("Not logged in to Gemini. Run 'gemini' in Terminal to authenticate."))
    }

    func testCB085ArgsErrorIsSurfaced() throws {
        XCTAssertThrowsError(try CodexBarUsageParser.parse(fixture("cb085_args_error"))) { error in
            guard case QuotaFetchError.invalidResponse(let message) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("unknown provider"), message)
        }
    }

    func testCB085ExtraRateWindowsAreParsedWithoutSourceIds() throws {
        let results = try CodexBarUsageParser.parse(fixture("cb085_antigravity"))
        guard case .snapshot(let snapshot)? = results.first else { return XCTFail("\(results)") }
        XCTAssertEqual(snapshot.provider, .antigravity)
        XCTAssertEqual(snapshot.source, "cli")
        XCTAssertEqual(snapshot.windows.map(\.id), ["primary", "extra-0"])
        XCTAssertEqual(snapshot.windows.map(\.label), ["Gemini Models", "Gemini weekly"])
        XCTAssertEqual(try XCTUnwrap(snapshot.windows[1].remainingFraction), 0.86, accuracy: 1e-9)
        XCTAssertEqual(snapshot.windows[1].durationSeconds, 604_800)
        XCTAssertFalse(String(describing: snapshot).contains("redacted-extra-window-id"))
    }
}
