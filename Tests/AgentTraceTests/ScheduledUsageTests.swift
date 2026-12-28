import Foundation
import Testing
@testable import AgentTrace

@MainActor
struct ScheduledUsageTests {
    private struct Fixture: UsageProvider {
        let id: String
        let displayName = "Fixture"
        let logoResource = "codex"
        var action: @Sendable () async -> Void = {}
        func fetchUsage() async throws -> ProviderUsage {
            await action()
            return ProviderUsage(fiveHour: .init(usedPercent: 15, resetsAt: nil))
        }
    }

    @Test func hiddenProvidersOnlyRefreshWhenNeeded() async {
        let store = UsageStore(providers: [Fixture(id: "needed"), Fixture(id: "other")], visible: { _ in false })
        await store.refresh()
        #expect(store.lastUpdated == nil)
        store.monitorSchedules(["needed"], now: Date())
        await store.refresh(force: true)
        #expect(store.schedulingUsage("needed", now: Date()) != nil)
        #expect(store.schedulingUsage("other", now: Date()) == nil)
        store.pauseForSleep()
        #expect(store.schedulingUsage("needed", now: Date()) == nil)
    }

    @Test func inFlightPreSleepReadingCannotAuthorizeSend() async {
        final class Holder: @unchecked Sendable {
            @MainActor weak var store: UsageStore?
        }
        let holder = Holder()
        let provider = Fixture(id: "sleep") { await holder.store?.pauseForSleep() }
        let store = UsageStore(providers: [provider], visible: { _ in true })
        holder.store = store
        await store.refresh()
        #expect(store.schedulingUsage("sleep", now: Date()) == nil)
        #expect(store.lastAttempted == nil)
    }
}
