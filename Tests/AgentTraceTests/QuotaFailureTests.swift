import Foundation
import Testing
@testable import AgentTrace

struct QuotaFailureTests {
    @Test func retainsOriginalReadingAcrossRepeatedTransientFailures() {
        let usage = ProviderUsage(fiveHour: .init(usedPercent: 42, resetsAt: nil), credentialScope: 7)
        let observedAt = Date(timeIntervalSince1970: 100)
        let stale = ProviderState.loaded(usage).afterFailure("Timed out", credentialScope: 7, observedAt: observedAt)
        #expect(stale == .stale(usage, observedAt: observedAt, message: "Timed out"))
        #expect(stale.afterFailure("Rate limited", credentialScope: 7, observedAt: observedAt)
            == .stale(usage, observedAt: observedAt, message: "Rate limited"))
        #expect(stale.afterFailure("Signed out", credentialScope: nil, observedAt: observedAt)
            == .failed("Signed out"))
        #expect(stale.afterFailure("Timed out", credentialScope: 8, observedAt: observedAt)
            == .failed("Timed out"))
    }
}
