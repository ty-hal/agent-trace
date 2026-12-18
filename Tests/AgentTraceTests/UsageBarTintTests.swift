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
}
