import XCTest
@testable import AIControlCenterCore

final class UsageFormattingTests: XCTestCase {
    func testPercentTextForRequiredValues() {
        XCTAssertEqual(UsageFormatting.percentText(0), "0%")
        XCTAssertEqual(UsageFormatting.percentText(0.18), "18%")
        XCTAssertEqual(UsageFormatting.percentText(0.20), "20%")
        XCTAssertEqual(UsageFormatting.percentText(0.72), "72%")
        XCTAssertEqual(UsageFormatting.percentText(1), "100%")
        XCTAssertEqual(UsageFormatting.percentText(0.29), "29%", "floating point must not drop a point")
        XCTAssertEqual(UsageFormatting.percentText(0.199), "19%", "round down: never overstate remaining")
    }

    func testNilAndInvalidAreNotZero() {
        XCTAssertEqual(UsageFormatting.percentText(nil), "N/A")
        XCTAssertEqual(UsageFormatting.percentText(.nan), "N/A")
        XCTAssertEqual(UsageFormatting.percentText(1.5), "N/A")
        XCTAssertEqual(UsageFormatting.percentText(-0.1), "N/A")
        XCTAssertNil(QuotaWindow(id: "x", label: "x", remainingFraction: 1.2).remainingFraction)
    }

    func testLowThreshold() {
        XCTAssertTrue(UsageFormatting.isLow(0))
        XCTAssertTrue(UsageFormatting.isLow(0.18))
        XCTAssertTrue(UsageFormatting.isLow(0.199))
        XCTAssertFalse(UsageFormatting.isLow(0.20))
        XCTAssertFalse(UsageFormatting.isLow(0.72))
        XCTAssertFalse(UsageFormatting.isLow(nil), "unknown is not 'low'")
    }

    func testCountdown() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func after(_ s: TimeInterval) -> Date { now.addingTimeInterval(s) }
        XCTAssertNil(UsageFormatting.countdown(to: nil, now: now))
        XCTAssertEqual(UsageFormatting.countdown(to: after(-5), now: now), "due")
        XCTAssertEqual(UsageFormatting.countdown(to: after(0), now: now), "due")
        XCTAssertEqual(UsageFormatting.countdown(to: after(30), now: now), "<1m")
        XCTAssertEqual(UsageFormatting.countdown(to: after(48 * 60), now: now), "48m")
        XCTAssertEqual(UsageFormatting.countdown(to: after(134 * 60 + 59), now: now), "2h 14m")
        XCTAssertEqual(UsageFormatting.countdown(to: after(3 * 3600), now: now), "3h")
        XCTAssertEqual(UsageFormatting.countdown(to: after(3 * 86_400 + 4 * 3600 + 120), now: now), "3d 4h")
        XCTAssertEqual(UsageFormatting.countdown(to: after(2 * 86_400), now: now), "2d")
    }

    func testAccessibilityLabel() {
        let now = Date(timeIntervalSince1970: 0)
        let window = QuotaWindow(id: "primary", label: "Session", remainingFraction: 0.18, resetAt: now.addingTimeInterval(48 * 60))
        let label = UsageFormatting.accessibilityLabel(provider: .claude, window: window, now: now)
        XCTAssertTrue(label.hasPrefix("Claude Session, 18 percent remaining, low, resets in"), label)

        let unknown = QuotaWindow(id: "primary", label: "Session", remainingFraction: nil)
        XCTAssertEqual(UsageFormatting.accessibilityLabel(provider: .codex, window: unknown, now: now), "Codex Session, not available")
    }
}
