import Foundation
import Testing
@testable import AgentTrace

@MainActor
struct ReceiptTests {
    @Test(arguments: [true, nil] as [Bool?])
    func unsafeThreadIsHeldBeforeConfiguration(pending: Bool?) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = DefaultContinuationRunner(t3Executable: { "/usr/bin/false" },
            questionState: { _, _ in pending })
        let store = ContinuationStore(storageURL: root.appendingPathComponent("queue"), runner: runner)
        _ = store.schedule(providerID: "fixture", target: .t3Thread(id: "question"),
                           sessionTitle: "hold", trigger: .atTime(Date(), waitForQuota: false))
        await store.evaluateDue()
        let held = try #require(store.pendingItems.first)
        #expect(held.isPaused)
        #expect(held.sentCount == 0)
        #expect(held.checkoutIssue != nil)
        #expect(held.attempts.isEmpty)
    }

    @Test func exactOutcomeSurvivesRestartAndDelay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = root.appendingPathComponent("state.sqlite").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [db, """
        CREATE TABLE orchestration_v2_projection_runs(run_id, status, thread_id, completed_at);
        CREATE TABLE orchestration_v2_projection_subagents(thread_id, status, completion_delivery_state);
        INSERT INTO orchestration_v2_projection_runs VALUES
          ('actual','failed','t','2026-01-01T01:00:00Z'),
          ('unrelated','completed','t','2026-01-01T02:00:00Z');
        """]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        let url = root.appendingPathComponent("queue")
        let end = try #require(ISO8601Timestamp.date(from: "2026-01-01T01:00:00Z"))
        var parent = ScheduledContinuation(providerID: "fixture", target: .t3Thread(id: "t"),
            sessionTitle: "parent", status: .sent)
        parent.checkoutRunID = "actual"
        parent.attempts = [.init(environmentID: nil, threadID: "t", runID: "actual", acceptedAt: end)]
        try ContinuationStore.write([parent], to: url)
        let store = ContinuationStore(storageURL: url, checkoutDatabase: { _ in db })
        await store.evaluateDue(now: end.addingTimeInterval(10800))
        let saved = try QueuePersistence.read(url: url)
        #expect(saved.first?.attempts.last?.outcome == "failed")
        var follow = ScheduledContinuation(providerID: "fixture", target: .t3Thread(id: "t"), sessionTitle: "child",
            trigger: .afterItem(parentID: parent.id, condition: .threadCompleted, delaySeconds: 10))
        func ready(_ seconds: Double) -> Bool {
            ContinuationPolicy.isReady(follow, now: end.addingTimeInterval(seconds), usage: nil, allItems: saved)
        }
        #expect(!ready(10800))
        follow.trigger = .afterItem(parentID: parent.id, condition: .threadSettled, delaySeconds: 10)
        #expect(!ready(9))
        #expect(ready(10))
    }
}

extension ReceiptTests {
    @Test func questionAppearingDuringConfigurationPreventsSend() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cli = root.appendingPathComponent("t3")
        let script = """
        #!/bin/sh
        if [ "$2" = configure ]; then
            touch "$0.question"
            printf '{"instanceId":"codex"}'
        else
            touch "$0.sent"
        fi
        """
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let runner = DefaultContinuationRunner(t3Executable: { cli.path }, codexT3Instances: { _ in ["codex"] },
            questionState: { _, _ in FileManager.default.fileExists(atPath: cli.path + ".question") })
        let item = ScheduledContinuation(providerID: "codex", target: .t3Thread(id: "t"), sessionTitle: "test")
        await #expect(throws: QuestionHold.self) { try await runner.send(item) }
        #expect(FileManager.default.fileExists(atPath: cli.path + ".question"))
        #expect(!FileManager.default.fileExists(atPath: cli.path + ".sent"))
    }
}
