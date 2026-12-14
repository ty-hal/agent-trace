import XCTest
@testable import Runway

final class MenuBarLabelTests: XCTestCase {
    func testUsesFiveHourWindowWhenBothWindowsAreAvailable() {
        let usage = ProviderUsage(
            fiveHour: UsageWindow(usedPercent: 23, resetsAt: nil),
            weekly: UsageWindow(usedPercent: 72, resetsAt: nil))

        XCTAssertEqual(MenuBarLabel.percentText(usage: usage), "23%")
    }

    func testFallsBackToWeeklyWindowWhenFiveHourIsUnavailable() {
        let usage = ProviderUsage(fiveHour: nil, weekly: UsageWindow(usedPercent: 19, resetsAt: nil))

        XCTAssertEqual(MenuBarLabel.percentText(usage: usage), "19%")
    }

    func testFallsBackToMonthlyWindowWhenShorterWindowsAreUnavailable() {
        let usage = ProviderUsage(
            fiveHour: nil,
            weekly: nil,
            monthly: UsageWindow(usedPercent: 44, resetsAt: nil))

        XCTAssertEqual(MenuBarLabel.percentText(usage: usage), "44%")
    }

    func testShowsDashWhenNoWindowIsAvailable() {
        XCTAssertEqual(MenuBarLabel.percentText(usage: ProviderUsage(fiveHour: nil, weekly: nil)), "–")
        XCTAssertEqual(MenuBarLabel.percentText(usage: nil), "–")
    }

    func testHidesPercentageWhenFallbackWeeklyWindowIsExhausted() {
        let usage = ProviderUsage(fiveHour: nil, weekly: UsageWindow(usedPercent: 100, resetsAt: nil))

        XCTAssertEqual(MenuBarLabel.percentText(usage: usage), "")
    }

    @MainActor func testUnchangedTokensReuseTheRenderedImage() {
        let tokens = [MenuBarLabel.Token(logoResource: "codex", text: "38%", locked: false)]
        let first = MenuBarLabel.image(tokens: tokens)

        XCTAssertTrue(MenuBarLabel.image(tokens: tokens) === first)

        let changed = MenuBarLabel.image(tokens: [MenuBarLabel.Token(logoResource: "codex", text: "", locked: true)])
        XCTAssertFalse(changed === first)
        XCTAssertNotEqual(changed.size, first.size)
    }
}
