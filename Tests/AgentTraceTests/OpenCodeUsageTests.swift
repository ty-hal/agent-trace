import Foundation
import Testing
@testable import AgentTrace

struct OpenCodeUsageTests {
    @Test func testMapsAllThreeWindows() throws {
        let usage = try decode("""
        {
          "usage": {
            "rolling": { "status": "ok", "percent": 12, "resetsAt": "2026-08-16T07:25:27.719Z" },
            "weekly": { "status": "ok", "percent": 37, "resetsAt": "2026-08-17T00:00:00.719Z" },
            "monthly": { "status": "ok", "percent": 18, "resetsAt": "2026-09-15T03:32:52.719Z" }
          }
        }
        """).providerUsage

        #expect(usage.fiveHour?.usedPercent == 12)
        #expect(usage.weekly?.usedPercent == 37)
        #expect(usage.monthly?.usedPercent == 18)
        #expect(usage.planLabel == "Go")

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        #expect(usage.fiveHour?.resetsAt == formatter.date(from: "2026-08-16T07:25:27.719Z"))
    }

    @Test func testParsesResetWithoutFractionalSeconds() throws {
        let usage = try decode("""
        { "usage": { "rolling": { "percent": 5, "resetsAt": "2026-08-16T07:25:27Z" } } }
        """).providerUsage

        let formatter = ISO8601DateFormatter()
        #expect(usage.fiveHour?.resetsAt == formatter.date(from: "2026-08-16T07:25:27Z"))
        #expect(usage.weekly == nil)
    }

    @Test func testMissingWindowsDoNotFakeZeroUsage() throws {
        let usage = try decode(#"{ "usage": {} }"#).providerUsage

        #expect(usage.fiveHour == nil)
        #expect(usage.weekly == nil)
        #expect(usage.monthly == nil)
        #expect(!usage.isBlocked)
    }

    @Test func testExhaustedMonthlyCapReadsAsBlocked() throws {
        let usage = try decode("""
        {
          "usage": {
            "rolling": { "percent": 0 },
            "weekly": { "percent": 12 },
            "monthly": { "percent": 100 }
          }
        }
        """).providerUsage

        #expect(usage.monthlyReached)
        #expect(usage.isBlocked)
        #expect(MenuBarLabel.percentText(usage: usage) == "")
    }

    @Test func testExhaustedFiveHourWindowReadsAsBlocked() throws {
        let usage = try decode("""
        { "usage": { "rolling": { "percent": 100 }, "weekly": { "percent": 61 } } }
        """).providerUsage

        #expect(usage.isBlocked)
        #expect(MenuBarLabel.percentText(usage: usage) == "")
    }

    // MARK: - auth.json

    @Test func testReadsAPIKeyFromCLIAuthFile() throws {
        let key = OpenCodeAuth.apiKey(fromAuthJSON: Data("""
        {
          "openai": { "type": "oauth", "access": "ey…", "refresh": "rt…" },
          "opencode-go": { "type": "api", "key": "sk-test-key" }
        }
        """.utf8))

        #expect(key == "sk-test-key")
    }

    @Test func testMissingOrEmptyGoEntryYieldsNoKey() throws {
        #expect(OpenCodeAuth.apiKey(fromAuthJSON: Data(#"{"openai":{"type":"oauth"}}"#.utf8)) == nil)
        #expect(OpenCodeAuth.apiKey(fromAuthJSON: Data(#"{"opencode-go":{"type":"api","key":""}}"#.utf8)) == nil)
        #expect(OpenCodeAuth.apiKey(fromAuthJSON: Data("not json".utf8)) == nil)
    }

    @Test func testUnavailableWindowIsDroppedRatherThanShownEmpty() throws {
        let usage = try decode("""
        {
          "usage": {
            "rolling": { "status": "unavailable", "percent": 0 },
            "weekly": { "status": "OK", "percent": 40 }
          }
        }
        """).providerUsage

        #expect(usage.fiveHour == nil)
        #expect(usage.weekly?.usedPercent == 40)
    }

    @Test func testRateLimitedRollingWindowIsShownAsExhausted() throws {
        let usage = try decode("""
        {
          "usage": {
            "rolling": {
              "status": "rate-limited",
              "percent": 100,
              "resetsAt": "2026-08-23T06:28:12.457Z"
            },
            "weekly": { "status": "ok", "percent": 73 },
            "monthly": { "status": "ok", "percent": 59 }
          }
        }
        """).providerUsage

        #expect(usage.fiveHour?.usedPercent == 100)
        #expect(usage.fiveHourReached)
        #expect(usage.isBlocked)
        #expect(MenuBarLabel.percentText(usage: usage) == "")
    }

    @Test func testKeyIsTrimmedSoTheAuthHeaderStaysWellFormed() throws {
        #expect(OpenCodeAuth.apiKey(fromAuthJSON: Data(#"{"opencode-go":{"key":"  sk-test-key\n"}}"#.utf8)) == "sk-test-key")
        #expect(OpenCodeAuth.apiKey(fromAuthJSON: Data(#"{"opencode-go":{"key":"   "}}"#.utf8)) == nil)
    }

    @Test func testAuthURLHonoursDataHomeOverride() throws {
        #expect(OpenCodeAuth.authURL(dataHome: "/tmp/xdg").path == "/tmp/xdg/opencode/auth.json")
        #expect(OpenCodeAuth.authURL(dataHome: "  ").path == FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/share/opencode/auth.json").path)
    }

    @Test func testLoginShellEnvRecoversAProfileVariable() throws {
        LoginShellEnv.resetCacheForTesting()
        #expect(LoginShellEnv.value("AGENTTRACE_DEFINITELY_UNSET_VAR") == nil)
        #expect(LoginShellEnv.value("HOME")?.isEmpty == false)
        #expect(LoginShellEnv.value("BAD; rm -rf /") == nil)
    }

    private func decode(_ json: String) throws -> OpenCodeUsageAPI.Response {
        try JSONDecoder().decode(OpenCodeUsageAPI.Response.self, from: Data(json.utf8))
    }
}
