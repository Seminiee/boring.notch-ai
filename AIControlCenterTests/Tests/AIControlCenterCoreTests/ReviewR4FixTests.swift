import XCTest
@testable import AIControlCenterCore

/// Regression tests for findings from Codex review round 4 (docs/REVIEW_HANDOFF.md §8).
final class AllowlistDisplayTextTests: XCTestCase {
    func testReviewerReproTokenSourceAndSpacedPathLabel() throws {
        let json = #"[{"provider":"codex","source":"sk-fixture123456","rateWindowLabels":{"primary":"/Volumes/Test/Private Folder/report.pdf"},"usage":{"primary":{"usedPercent":10,"windowMinutes":300}}}]"#
        let results = try CodexBarUsageParser.parse(Data(json.utf8))
        guard case .snapshot(let snapshot)? = results.first else { return XCTFail("\(results)") }
        XCTAssertNil(snapshot.source)
        XCTAssertEqual(snapshot.windows[0].label, "Session", "unsafe label falls back to the app's own label")
        XCTAssertFalse(String(describing: snapshot).contains("Folder"))
        XCTAssertFalse(String(describing: snapshot).contains("fixture123456"))
    }

    func testPlainLabelsAreKept() {
        for label in ["Session", "Weekly", "Gemini Models", "Gemini weekly", "Sonnet", "Opus 4.5", "Pro (beta)"] {
            XCTAssertEqual(CodexBarUsageParser.plainDisplayText(label, maxLength: 32), label)
        }
    }

    func testUnsafeLabelsAreRejected() {
        for label in ["/Volumes/x", "me@example.com", "token=abc", "sk-abcdef123456", "abc123def456ghi",
                      "a\nb", "", String(repeating: "a", count: 40), "Label: value", "<path…>"] {
            XCTAssertNil(CodexBarUsageParser.plainDisplayText(label, maxLength: 32), label)
        }
    }

    func testPlanLabelUsesAllowlistShape() throws {
        let json = #"[{"provider":"codex","usage":{"loginMethod":"sk-abcdef123456","primary":null}}]"#
        guard case .snapshot(let snapshot)? = try CodexBarUsageParser.parse(Data(json.utf8)).first else { return XCTFail() }
        XCTAssertNil(snapshot.planLabel)
    }
}

final class SanitizerRound4Tests: XCTestCase {
    func testReviewerReproInputs() {
        let cases = [
            "Deleted file: /Volumes/Test/Private Folder/report.pdf",
            "Cookie: sid=synthetic123",
            "Authorization: Bearer synthetic123",
            "source sk-fixture123456",
        ]
        for input in cases {
            let clean = UsageTextSanitizer.sanitize(input)
            for secret in ["Folder", "report.pdf", "synthetic123", "fixture123456"] {
                XCTAssertFalse(clean.contains(secret), "\(input) → \(clean)")
            }
        }
    }
}
