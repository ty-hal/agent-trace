import Foundation
import XCTest
@testable import Runway

final class AntigravityUsageTests: XCTestCase {
    func testMapsBothQuotaGroupsByBucketID() throws {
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

        XCTAssertEqual(usage.fiveHour?.usedPercent, 25)
        XCTAssertEqual(usage.weekly?.usedPercent, 75)
        XCTAssertEqual(usage.weekly?.resetsAt, Date(timeIntervalSince1970: 1797521896))
        XCTAssertEqual(usage.modelFiveHour.first?.window.usedPercent, 50)
        XCTAssertEqual(usage.modelWeekly.first?.window.usedPercent, 0)
        XCTAssertNil(usage.modelWeekly.first?.window.resetsAt)
    }

    func testLiveCLI() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUNWAY_TEST_AGY"] == "1")
        let usage = try await AntigravityProvider().fetchUsage()
        XCTAssertNotNil(usage.fiveHour)
        XCTAssertNotNil(usage.weekly)
        XCTAssertEqual(usage.modelFiveHour.count, 1)
        XCTAssertEqual(usage.modelWeekly.count, 1)
    }

    func testDoesNotTreatFailedCommandAsQuotaData() {
        XCTAssertThrowsError(try AntigravityProvider.parseUsage(Data(#"{"status":"ERROR"}"#.utf8)))
    }
}
