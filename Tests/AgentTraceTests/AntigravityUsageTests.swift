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
}
