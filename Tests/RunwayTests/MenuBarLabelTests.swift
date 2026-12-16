import Foundation
import Testing
@testable import Runway

struct MenuBarLabelTests {
    @Test func testUsesFiveHourWindowWhenBothWindowsAreAvailable() {
        let usage = ProviderUsage(
            fiveHour: UsageWindow(usedPercent: 23, resetsAt: nil),
            weekly: UsageWindow(usedPercent: 72, resetsAt: nil))

        #expect(MenuBarLabel.percentText(usage: usage) == "23%")
    }

    @Test func testFallsBackToWeeklyWindowWhenFiveHourIsUnavailable() {
        let usage = ProviderUsage(fiveHour: nil, weekly: UsageWindow(usedPercent: 19, resetsAt: nil))

        #expect(MenuBarLabel.percentText(usage: usage) == "19%")
    }

    @Test func testFallsBackToMonthlyWindowWhenShorterWindowsAreUnavailable() {
        let usage = ProviderUsage(
            fiveHour: nil,
            weekly: nil,
            monthly: UsageWindow(usedPercent: 44, resetsAt: nil))

        #expect(MenuBarLabel.percentText(usage: usage) == "44%")
    }

    @Test func testShowsDashWhenNoWindowIsAvailable() {
        #expect(MenuBarLabel.percentText(usage: ProviderUsage(fiveHour: nil, weekly: nil)) == "–")
        #expect(MenuBarLabel.percentText(usage: nil) == "–")
    }

    @Test func testHidesPercentageWhenFallbackWeeklyWindowIsExhausted() {
        let usage = ProviderUsage(fiveHour: nil, weekly: UsageWindow(usedPercent: 100, resetsAt: nil))

        #expect(MenuBarLabel.percentText(usage: usage) == "")
    }

    @Test @MainActor func testUnchangedTokensReuseTheRenderedImage() {
        let tokens = [MenuBarLabel.Token(logoResource: "codex", text: "38%", locked: false)]
        let first = MenuBarLabel.image(tokens: tokens)

        #expect(MenuBarLabel.image(tokens: tokens) === first)

        let changed = MenuBarLabel.image(tokens: [MenuBarLabel.Token(logoResource: "codex", text: "", locked: true)])
        #expect(changed !== first)
        #expect(changed.size != first.size)
    }

    @Test @MainActor func testActiveCountChangesRenderedImage() {
        let base = [MenuBarLabel.Token(logoResource: "codex", text: "21%", locked: false, activeCount: 0)]
        let withActive = [MenuBarLabel.Token(logoResource: "codex", text: "21%", locked: false, activeCount: 2)]
        let first = MenuBarLabel.image(tokens: base)
        let second = MenuBarLabel.image(tokens: withActive)
        #expect(second !== first)
        #expect(second.size.width > first.size.width)
    }
}
