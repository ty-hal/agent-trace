import Foundation
import Testing
@testable import AgentTrace

@Suite("Scheduled Continuations")
struct ContinuationTests {
    private actor MockRunner: ContinuationRunner {
        var sent: [ScheduledContinuation] = []
        var shouldFail = false

        func setShouldFail(_ value: Bool) {
            shouldFail = value
        }

        func send(_ continuation: ScheduledContinuation) async throws {
            if shouldFail {
                throw ContinuationRunnerError.commandFailed("mock", exitCode: 1, stderr: "boom")
            }
            sent.append(continuation)
        }

        func sentIDs() -> [UUID] {
            sent.map(\.id)
        }
    }

    private func tempStorageURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-trace-continuation-tests-\(UUID().uuidString)")
            .appendingPathComponent("continuations.json")
    }

    @Test("ContinuationPolicy requires reset+buffer elapsed and unblocked usage")
    func policyReadiness() {
        let resetAt = Date(timeIntervalSince1970: 1_800_000_000)
        let item = ScheduledContinuation(
            providerID: "codex",
            target: .t3Thread(id: "t-1"),
            sessionTitle: "Fix tests",
            scheduledFor: resetAt,
            bufferSeconds: 60
        )

        let blocked = ProviderUsage(fiveHour: UsageWindow(usedPercent: 100, resetsAt: resetAt))
        let unblocked = ProviderUsage(fiveHour: UsageWindow(usedPercent: 12, resetsAt: resetAt.addingTimeInterval(18_000)))

        #expect(!ContinuationPolicy.isReady(item, now: resetAt, usage: unblocked))
        #expect(!ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(59), usage: unblocked))
        #expect(!ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(120), usage: blocked))
        #expect(!ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(120), usage: nil))
        #expect(ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(60), usage: unblocked))

        var cancelled = item
        cancelled.status = .cancelled
        #expect(!ContinuationPolicy.isReady(cancelled, now: resetAt.addingTimeInterval(120), usage: unblocked))
    }

    @Test("ContinuationStore persists, replaces pending items, cancels, and fires when ready")
    @MainActor
    func storeLifecycleAndDispatch() async {
        let url = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let runner = MockRunner()
        let store = ContinuationStore(storageURL: url, runner: runner)
        let resetAt = Date(timeIntervalSince1970: 1_800_000_000)

        let first = store.schedule(
            providerID: "codex",
            target: .codexSession(id: "s-1"),
            sessionTitle: "Session 1",
            prompt: "Old prompt",
            resetsAt: resetAt
        )
        let replacement = store.schedule(
            providerID: "codex",
            target: .codexSession(id: "s-1"),
            sessionTitle: "Session 1",
            prompt: "New prompt",
            resetsAt: resetAt
        )

        #expect(store.pendingItems.count == 1)
        #expect(store.pendingItems.first?.id == replacement.id)
        #expect(store.pendingItems.first?.id != first.id)
        #expect(store.pendingContinuation(for: "s-1")?.prompt == "New prompt")

        // Reload from disk to confirm persistence.
        let reloaded = ContinuationStore(storageURL: url, runner: runner)
        #expect(reloaded.pendingItems.count == 1)
        #expect(reloaded.pendingItems.first?.prompt == "New prompt")

        // Blocked usage should not fire.
        await reloaded.evaluateDue(now: resetAt.addingTimeInterval(120)) { _ in
            ProviderUsage(fiveHour: UsageWindow(usedPercent: 100, resetsAt: resetAt))
        }
        #expect(await runner.sentIDs().isEmpty)

        // Unblocked usage past buffer fires.
        await reloaded.evaluateDue(now: resetAt.addingTimeInterval(120)) { _ in
            ProviderUsage(fiveHour: UsageWindow(usedPercent: 0, resetsAt: resetAt.addingTimeInterval(18_000)))
        }
        #expect(await runner.sentIDs() == [replacement.id])
        #expect(reloaded.pendingItems.isEmpty)
        #expect(reloaded.items.first?.status == .sent)
    }

    @Test("T3 sends a due Gemini prompt through the local CLI without an MCP token")
    @MainActor
    func localT3Send() async throws {
        let url = tempStorageURL()
        let directory = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cli = directory.appendingPathComponent("t3")
        let script = """
        #!/bin/sh
        [ "$#" = 4 ] && [ "$1" = thread ] && [ "$2" = send ] && [ "$3" = t-3 ] && [ "$4" = - ] || exit 1
        cat > "$0.prompt"
        """
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let runner = DefaultContinuationRunner(t3Executable: { cli.path }, t3Token: { "  " })
        let store = ContinuationStore(storageURL: url, runner: runner)
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let prompt = "--continue\nReview 'Gemini' & $PATH"
        store.schedule(providerID: "antigravity", target: .t3Thread(id: "t-3"),
                       sessionTitle: "Gemini", prompt: prompt, resetsAt: reset)
        await store.evaluateDue(now: reset.addingTimeInterval(120)) { _ in
            ProviderUsage(fiveHour: UsageWindow(usedPercent: 0, resetsAt: reset.addingTimeInterval(18_000)))
        }
        #expect(store.items.first?.status == .sent)
        #expect(try String(contentsOf: cli.appendingPathExtension("prompt"), encoding: .utf8) == prompt)
    }

    @Test("ContinuationStore records failure when runner throws")
    @MainActor
    func runnerFailure() async {
        let url = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let runner = MockRunner()
        await runner.setShouldFail(true)
        let store = ContinuationStore(storageURL: url, runner: runner)
        let resetAt = Date(timeIntervalSince1970: 1_800_000_000)

        let entry = store.schedule(
            providerID: "codex",
            target: .t3Thread(id: "t-2"),
            sessionTitle: "Thread 2",
            resetsAt: resetAt
        )

        await store.evaluateDue(now: resetAt.addingTimeInterval(120)) { _ in
            ProviderUsage(fiveHour: UsageWindow(usedPercent: 0, resetsAt: resetAt.addingTimeInterval(18_000)))
        }
        #expect(store.pendingItems.isEmpty)
        if case let .failed(message) = store.items.first(where: { $0.id == entry.id })?.status {
            #expect(message.contains("boom"))
        } else {
            Issue.record("Expected failed status")
        }
    }
}
