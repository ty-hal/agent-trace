import Foundation
import Testing
@testable import AgentTrace

@MainActor
struct DispatchClaimTests {
    private actor Counter: ContinuationRunner {
        var count = 0
        func send(_ item: ScheduledContinuation) async throws -> ContinuationDispatchResult {
            count += 1
            return .init()
        }
    }

    @Test func restartDoesNotReplayAndRequiresMatchingReceipt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = root.appendingPathComponent("queue.sqlite")
        let db = root.appendingPathComponent("state.sqlite").path
        let date = try #require(ISO8601Timestamp.date(from: "2026-01-01T00:00:00Z"))
        var item = ScheduledContinuation(providerID: "fixture", target: .t3Thread(id: "source"),
            sessionTitle: "claim", trigger: .atTime(date), status: .running)
        let claim = DispatchClaim(environmentID: "env", target: item.target, startedAt: date)
        item.claim = claim
        try ContinuationStore.write([item], to: storage)
        let counter = Counter()
        let store = ContinuationStore(storageURL: storage, runner: counter)
        await store.evaluateDue(now: date.addingTimeInterval(3600))
        await store.runNow(id: item.id)
        #expect(await counter.count == 0)
        try Data("env".utf8).write(to: root.appendingPathComponent("environment-id"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [db, """
        CREATE TABLE orchestration_v2_projection_runs(run_id, thread_id, requested_at);
        INSERT INTO orchestration_v2_projection_runs VALUES
        ('old','source','2025-12-30T00:00:00Z'),
        ('wrong','unrelated','2026-01-01T00:00:02Z'),
        ('accepted','source','2026-01-01T00:00:01Z');
        """]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        for invalid in ["old", "wrong", "missing"] {
            #expect(throws: (any Error).self) { try claim.reconcile(&item, run: invalid, database: db) }
        }
        try claim.reconcile(&item, run: "accepted", database: db)
        #expect(item.claim == nil)
        #expect(item.attempts.map(\.runID) == ["accepted"])
        #expect(item.status == .sent)
        #expect(throws: (any Error).self) { try claim.reconcile(&item, run: "accepted", database: db) }
    }
}

extension DispatchClaimTests {
    private struct ExitRunner: ContinuationRunner {
        let marker: URL
        let accepted: Bool
        func send(_ item: ScheduledContinuation) async throws -> ContinuationDispatchResult {
            try Data((accepted ? "accepted" : "claimed").utf8).write(to: marker, options: .withoutOverwriting)
            Darwin._exit(accepted ? 74 : 73)
        }
    }

    // Driven by Scripts/check-dispatch-restart.py in a separate test process.
    @Test func dispatchCrashProbe() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["AT_CRASH_FIXTURE"], let mode = env["AT_CRASH_MODE"] else { return }
        let root = URL(fileURLWithPath: path)
        try #require(root.lastPathComponent.hasPrefix("at-crash-"))
        let storage = root.appendingPathComponent("queue.sqlite")
        let marker = root.appendingPathComponent("marker")
        if mode == "restart" {
            let counter = Counter()
            let store = ContinuationStore(storageURL: storage, runner: counter)
            let item = try #require(store.items.first)
            #expect(item.claim != nil)
            await store.evaluateDue(now: Date().addingTimeInterval(3600))
            await store.runNow(id: item.id)
            #expect(await counter.count == 0)
            try Data().write(to: root.appendingPathComponent("checked"))
            return
        }
        try #require(!FileManager.default.fileExists(atPath: storage.path))
        let store = ContinuationStore(storageURL: storage, runner: ExitRunner(marker: marker, accepted: mode == "accepted"))
        let item = store.schedule(providerID: "fixture", target: .t3Thread(id: "fixture"), sessionTitle: "Crash")
        await store.runNow(id: item.id)
        Issue.record("Expected process exit inside fake runner")
    }
}
