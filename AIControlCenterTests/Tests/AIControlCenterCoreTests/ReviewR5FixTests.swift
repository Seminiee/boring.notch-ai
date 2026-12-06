import XCTest
@testable import AIControlCenterCore

/// Regression tests for findings from Codex review round 5 (docs/REVIEW_HANDOFF.md §8).
final class StrictDisplayTextTests: XCTestCase {
    func testReviewerReproShortMixedTokenIsRejectedEverywhere() throws {
        // Round 5, P1-2: "sk-test12345" split into a 9-character piece and slipped through.
        XCTAssertNil(CodexBarUsageParser.plainDisplayText("sk-test12345", maxLength: 32))
        let json = #"[{"provider":"codex","rateWindowLabels":{"primary":"sk-test12345"},"usage":{"loginMethod":"sk-test12345","primary":{"usedPercent":1,"windowMinutes":300}}}]"#
        guard case .snapshot(let snapshot)? = try CodexBarUsageParser.parse(Data(json.utf8)).first else { return XCTFail() }
        XCTAssertEqual(snapshot.windows[0].label, "Session")
        XCTAssertNil(snapshot.planLabel)
        XCTAssertFalse(String(describing: snapshot).contains("test12345"))
    }

    func testAnyWordMixingLettersAndDigitsIsRejected() {
        for label in ["abc123", "a1", "v2", "Pro2", "x9y8", "Gemini2", "test12345", "2fa", "id-7f3a"] {
            XCTAssertNil(CodexBarUsageParser.plainDisplayText(label, maxLength: 32), label)
            XCTAssertNil(CodexBarUsageParser.plainDisplayText("Model \(label)", maxLength: 32), label)
        }
    }

    func testRealisticLabelsStillPass() {
        for label in ["Session", "Weekly", "Gemini Models", "Gemini weekly", "Sonnet", "Opus 4.5",
                      "Gemini 2.5 Pro", "Pro (beta)", "Pro-Max", "Plus"] {
            XCTAssertEqual(CodexBarUsageParser.plainDisplayText(label, maxLength: 32), label)
        }
    }

    func testShapeLimits() {
        XCTAssertNil(CodexBarUsageParser.plainDisplayText("a  b", maxLength: 32), "double space")
        XCTAssertNil(CodexBarUsageParser.plainDisplayText("one two three four five", maxLength: 32), "> 4 words")
        XCTAssertNil(CodexBarUsageParser.plainDisplayText("4.5 Opus", maxLength: 32), "starts with a number")
        XCTAssertNil(CodexBarUsageParser.plainDisplayText(String(repeating: "a", count: 17), maxLength: 32), "word > 16 letters")
    }

    func testJSONQuotedCookieHeaderIsDropped() {
        let clean = UsageTextSanitizer.sanitize(#"{"Cookie":"theme=light; private_id=fixture123"}"#)
        XCTAssertFalse(clean.contains("fixture123"), clean)
        XCTAssertFalse(clean.contains("theme=light"), clean)
    }

    // Pre-push self-review findings (same classes, closed in the same commit).
    func testEscapedJSONHeaderCompoundKeysAndQuotedValues() {
        let inputs = [
            #"{\"Cookie\":\"theme=light; private_id=fixture123\"}"#,
            "DB_PASSWORD=fixture123 MY_TOKEN=fixture123 OPENAI_API_KEY=fixture123 accessToken=fixture123",
            #"password: "correct fixture123" rest"#,
        ]
        for input in inputs {
            XCTAssertFalse(UsageTextSanitizer.sanitize(input).contains("fixture123"), input)
        }
        XCTAssertEqual(UsageTextSanitizer.sanitize("Resets (Asia/Seoul) Session"), "Resets (Asia/Seoul) Session")
    }

    func testLabelsWithLineBreaksAreRejected() {
        XCTAssertNil(CodexBarUsageParser.plainDisplayText("Session\n", maxLength: 32))
        XCTAssertNil(CodexBarUsageParser.plainDisplayText("Ses\tsion", maxLength: 32))
    }
}
