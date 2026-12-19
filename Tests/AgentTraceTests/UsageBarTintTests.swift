import AppKit
import Testing
@testable import AgentTrace

struct UsageBarTintTests {
    @Test func testTintMatchesDisplayedRoundedPercent() {
        #expect(UsageBarView.tint(forUsedPercent: 49.4) == .systemGreen)
        #expect(UsageBarView.tint(forUsedPercent: 49.6) == .systemYellow)
        #expect(UsageBarView.tint(forUsedPercent: 74.6) == .systemOrange)
        #expect(UsageBarView.tint(forUsedPercent: 89.6) == .systemRed)
        #expect(UsageBarView.tint(forUsedPercent: 100) == .systemRed)
    }

    @Test func testResetCountdownWording() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(resetCountdown(nil, now: now) == nil)
        #expect(resetCountdown(now.addingTimeInterval(-30), now: now) == "resets now")
        #expect(resetCountdown(now, now: now) == "resets now")
        #expect(resetCountdown(now.addingTimeInterval(30), now: now) == "resets in <1m")
        #expect(resetCountdown(now.addingTimeInterval(5 * 60), now: now) == "resets in 5m")
        #expect(resetCountdown(now.addingTimeInterval(2 * 3_600 + 15 * 60), now: now) == "resets in 2h 15m")
        #expect(resetCountdown(now.addingTimeInterval(5 * 86_400 + 4 * 3_600), now: now) == "resets in 5d 4h")
    }
}
