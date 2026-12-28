import Foundation
import Testing
@testable import AgentTrace

struct QuotaPolicyTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func staleUnknownAndModelLimits() {
        var usage = ProviderUsage(fiveHour: .init(usedPercent: 20, resetsAt: nil))
        #expect(QuotaPolicy.usable(.stale(usage, observedAt: now, message: "offline"), observed: now, now: now) == nil)
        #expect(QuotaPolicy.usable(.loaded(usage), observed: now.addingTimeInterval(-121), now: now) == nil)
        #expect(QuotaPolicy.usable(.loaded(usage), observed: now, now: now) == usage)
        #expect(QuotaPolicy.usable(.loaded(ProviderUsage()), observed: now, now: now) == nil)
        usage.modelWeekly = [.init(title: "model-a", window: .init(usedPercent: 100, resetsAt: nil))]
        #expect(QuotaPolicy.available(usage, model: "model-b"))
        #expect(!QuotaPolicy.available(usage, model: "model-a"))
    }

    @Test func exhaustedWeeklyWindowDeterminesRetry() {
        let week = now.addingTimeInterval(72000)
        let usage = ProviderUsage(fiveHour: .init(usedPercent: 100, resetsAt: now.addingTimeInterval(60)),
                                  weekly: .init(usedPercent: 100, resetsAt: week),
                                  monthly: .init(usedPercent: 5, resetsAt: now.addingTimeInterval(80000)))
        #expect(QuotaPolicy.retryDate(usage, model: nil, now: now) == week)
        #expect(QuotaPolicy.retryDate(nil, model: nil, now: now) == now.addingTimeInterval(300))
    }

    @Test func blockedHourUsesBoundedFallback() {
        var clock = now
        var count = 0
        while clock < now.addingTimeInterval(3600), count < 3601 {
            clock.addTimeInterval(QuotaPolicy.nextDelay(dates: [now], polling: false, now: clock, fallback: 30))
            count += 1
        }
        #expect(count == 120)
        #expect(QuotaPolicy.nextDelay(dates: [now, now.addingTimeInterval(3)], polling: false, now: now, fallback: 30) == 3)
    }

    @Test func strictResetWaitsForBufferAndFreshCapacity() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let spec = ScheduleCLI.BatchItemSpec(providerID: "fixture", targetType: "t3Thread", threadID: "a",
            prompt: "check", triggerType: "strictReset", at: ISO8601Timestamp.string(from: now), bufferSeconds: 30)
        let item = try #require(ScheduleCLI.applyBatch(specs: [spec], storageURL: directory.appendingPathComponent("q")).first)
        let usage = ProviderUsage(fiveHour: .init(usedPercent: 1, resetsAt: nil))
        #expect(!ContinuationPolicy.isReady(item, now: now, usage: usage))
        #expect(!ContinuationPolicy.isReady(item, now: now.addingTimeInterval(30), usage: nil))
        #expect(ContinuationPolicy.isReady(item, now: now.addingTimeInterval(30), usage: usage))
    }
}
