import XCTest
@testable import AIControlCenterCore

/// Regression tests for findings from Codex review round 3 (docs/REVIEW_HANDOFF.md §8).
final class SuccessPayloadPrivacyTests: XCTestCase {
    func testReviewerReproSourceAndLabelDoNotCarryIdentifiers() throws {
        let json = #"[{"provider":"codex","source":"demo@example.invalid","rateWindowLabels":{"primary":"/Volumes/Demo/quota.json"},"usage":{"primary":{"usedPercent":10}}}]"#
        let results = try CodexBarUsageParser.parse(Data(json.utf8))
        guard case .snapshot(let snapshot)? = results.first else { return XCTFail("\(results)") }
        XCTAssertNil(snapshot.source, "free-text source is dropped")
        XCTAssertFalse(snapshot.windows[0].label.contains("Volumes"), snapshot.windows[0].label)
        XCTAssertFalse(String(describing: snapshot).contains("@"))
    }

    func testKnownAndPlainSourcesSurvive() {
        XCTAssertEqual(CodexBarUsageParser.normalizedSource("oauth"), "oauth")
        XCTAssertEqual(CodexBarUsageParser.normalizedSource("OpenAI-Web"), "openai-web")
        XCTAssertNil(CodexBarUsageParser.normalizedSource("new-source-2"), "allowlist only (round 4)")
        XCTAssertNil(CodexBarUsageParser.normalizedSource("cli at /tmp/x"))
        XCTAssertNil(CodexBarUsageParser.normalizedSource(String(repeating: "a", count: 30)))
    }

    func testPathRuleKeepsOrdinaryText() {
        XCTAssertEqual(UsageTextSanitizer.sanitize("Resets Dec 8 at 3:59pm (Asia/Seoul)"), "Resets Dec 8 at 3:59pm (Asia/Seoul)")
        XCTAssertEqual(UsageTextSanitizer.sanitize("Gemini Models"), "Gemini Models")
        XCTAssertEqual(UsageTextSanitizer.sanitize("see /Volumes/Demo/QA.txt now"), "see <path…>")
        XCTAssertEqual(UsageTextSanitizer.sanitize("~/secret/file"), "<path…>")
    }
}
