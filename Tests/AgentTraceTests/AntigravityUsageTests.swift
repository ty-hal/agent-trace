import Foundation
import Testing
@testable import AgentTrace

struct AntigravityUsageTests {
    @Test func testMapsBothQuotaGroupsByBucketID() throws {
        let usage = try AntigravityProvider.parseUsage(Data("""
        {"status":"SUCCESS","command":{"data":{"groups":[
          {"buckets":[
            {"id":"3p-weekly","remaining_fraction":1},
            {"id":"3p-5h","remaining_fraction":0.5}
          ]},
          {"buckets":[
            {"id":"gemini-weekly","remaining_fraction":0.25,"reset_time":"2026-12-17T15:38:16Z"},
            {"id":"gemini-5h","remaining_fraction":0.75}
          ]}
        ]}}}
        """.utf8))

        #expect(usage.fiveHour?.usedPercent == 25)
        #expect(usage.weekly?.usedPercent == 75)
        #expect(usage.weekly?.resetsAt == Date(timeIntervalSince1970: 1797521896))
        #expect(usage.modelFiveHour.first?.window.usedPercent == 50)
        #expect(usage.modelWeekly.first?.window.usedPercent == 0)
        #expect(usage.modelWeekly.first?.window.resetsAt == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["AGENTTRACE_TEST_AGY"] == "1"))
    func testLiveCLI() async throws {
        let usage = try await AntigravityProvider().fetchUsage()
        #expect(usage.fiveHour != nil)
        #expect(usage.weekly != nil)
        #expect(usage.modelFiveHour.count == 1)
        #expect(usage.modelWeekly.count == 1)
    }

    @Test func testDoesNotTreatFailedCommandAsQuotaData() {
        #expect(throws: (any Error).self) { try AntigravityProvider.parseUsage(Data(#"{"status":"ERROR"}"#.utf8)) }
    }

    @Test func testSanitizedEnvironmentStripsHarnessOverrides() {
        let env = AntigravityProvider.sanitizedEnvironment([
            "HOME": "/Users/test",
            "PATH": "/usr/bin:/bin",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
            "AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1",
            "AGY_ACP_FORCE_FILE_STORAGE": "1",
            "GEMINI_HOME": "/tmp/gemini",
            "ANTIGRAVITY_AGENT": "1",
            "ANTIGRAVITY_LS_ADDRESS": "localhost:1234",
        ])

        #expect(env == [
            "HOME": "/Users/test",
            "PATH": "/usr/bin:/bin",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
        ])
    }

    @Test func testFailureMessageDetectsSignInError() {
        let signIn = Data("\rError: Please sign in to view account usage. Launch the CLI without arguments to sign in.\n".utf8)
        #expect(AntigravityProvider.failureMessage(stderr: signIn) == "Antigravity is signed out. Run agy in Terminal to sign in.")

        let other = Data("unexpected failure".utf8)
        #expect(AntigravityProvider.failureMessage(stderr: other) == "Could not read Antigravity quotas. Check agy usage in Terminal.")
        #expect(AntigravityProvider.failureMessage(stderr: Data()) == "Could not read Antigravity quotas. Check agy usage in Terminal.")
    }
}
