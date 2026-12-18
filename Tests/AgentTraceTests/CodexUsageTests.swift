import Foundation
import Testing
@testable import AgentTrace

struct CodexUsageTests {
    @Test func testWeeklyWindowPromotedToPrimaryWhenFiveHourLimitIsDisabled() throws {
        let response = try decode("""
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {
              "used_percent": 17,
              "limit_window_seconds": 604800,
              "reset_at": 1785635172
            },
            "secondary_window": null
          }
        }
        """)

        #expect(response.providerUsage.fiveHour == nil)
        #expect(response.providerUsage.weekly == UsageWindow(
            usedPercent: 17,
            resetsAt: Date(timeIntervalSince1970: 1785635172)))
        #expect(response.providerUsage.planLabel == "Plus")
    }

    @Test func testNormalResponseClassifiesBothWindowsByDuration() throws {
        let response = try decode("""
        {
          "rate_limit": {
            "primary_window": {
              "used_percent": 23,
              "limit_window_seconds": 18000,
              "reset_at": 1785086340
            },
            "secondary_window": {
              "used_percent": 22,
              "limit_window_seconds": 604800,
              "reset_at": 1785297540
            }
          }
        }
        """)

        #expect(response.providerUsage.fiveHour?.usedPercent == 23)
        #expect(response.providerUsage.weekly?.usedPercent == 22)
    }

    @Test func testOlderResponseWithoutDurationsUsesPositionalFallback() throws {
        let response = try decode("""
        {
          "rate_limit": {
            "primary_window": {
              "used_percent": 31,
              "reset_at": 1785086340
            },
            "secondary_window": {
              "used_percent": 42,
              "reset_at": 1785297540
            }
          }
        }
        """)

        #expect(response.providerUsage.fiveHour?.usedPercent == 31)
        #expect(response.providerUsage.weekly?.usedPercent == 42)
    }

    @Test func testResetCreditsCacheRespectsAccountCountExpiryAndBackoff() async {
        let cache = CodexResetCreditsCache()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = base.addingTimeInterval(3600)
        let credits = UsageResetCredits(availableCount: 1, expirations: [expiry])

        await cache.store(credits, accountId: "acct-1", now: base)

        // Hit within TTL for same account and count
        #expect(await cache.validEntry(accountId: "acct-1", expectedCount: 1, now: base.addingTimeInterval(60)) == credits)
        // Miss on account switch
        #expect(await cache.validEntry(accountId: "acct-2", expectedCount: 1, now: base.addingTimeInterval(60)) == nil)
        // Miss when summary count changes
        #expect(await cache.validEntry(accountId: "acct-1", expectedCount: 2, now: base.addingTimeInterval(60)) == nil)
        // Miss after TTL (15m)
        #expect(await cache.validEntry(accountId: "acct-1", expectedCount: 1, now: base.addingTimeInterval(15 * 60)) == nil)
        // Miss once an expiration has passed
        let soonExpiring = UsageResetCredits(availableCount: 1, expirations: [base.addingTimeInterval(30)])
        await cache.store(soonExpiring, accountId: "acct-1", now: base)
        #expect(await cache.validEntry(accountId: "acct-1", expectedCount: 1, now: base.addingTimeInterval(30)) == nil)

        // Backoff window
        await cache.setBackoff(seconds: 300, now: base)
        #expect(await cache.isBackedOff(now: base.addingTimeInterval(100)) == true)
        #expect(await cache.isBackedOff(now: base.addingTimeInterval(300)) == false)
    }

    private func decode(_ json: String) throws -> CodexUsageAPI.Response {
        try JSONDecoder().decode(
            CodexUsageAPI.Response.self,
            from: Data(json.utf8))
    }
}
