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

        func send(_ continuation: ScheduledContinuation) async throws -> ContinuationDispatchResult {
            if shouldFail {
                throw ContinuationRunnerError.commandFailed("mock", exitCode: 1, stderr: "boom")
            }
            sent.append(continuation)
            return ContinuationDispatchResult(threadID: ContinuationPolicy.threadIDFromTarget(continuation.target))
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

    @Test("ContinuationPolicy fires onQuotaReset as soon as usage is unblocked, while repeating waits for next reset+buffer")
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
        let nearlyExhausted = ProviderUsage(fiveHour: UsageWindow(usedPercent: 99, resetsAt: resetAt))
        let unblocked = ProviderUsage(fiveHour: UsageWindow(usedPercent: 12, resetsAt: resetAt.addingTimeInterval(18_000)))

        #expect(ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(-600), usage: unblocked))
        #expect(!ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(-600), usage: nearlyExhausted))
        #expect(ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(60), usage: nearlyExhausted))
        #expect(!ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(120), usage: blocked))
        #expect(!ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(120), usage: nil))
        #expect(ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(60), usage: unblocked))

        var repeating = item
        repeating.repeatOnReset = true
        repeating.sentCount = 1
        #expect(!ContinuationPolicy.isReady(repeating, now: resetAt, usage: unblocked))
        #expect(!ContinuationPolicy.isReady(repeating, now: resetAt.addingTimeInterval(59), usage: unblocked))
        #expect(ContinuationPolicy.isReady(repeating, now: resetAt.addingTimeInterval(60), usage: unblocked))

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
            resetsAt: resetAt,
            replaceExisting: true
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

    @Test("Chained new thread + sameThreadAs + afterItem(.threadCompleted) dispatches in order")
    @MainActor
    func chainedNewThreadAndSameThread() async {
        final class RecordingRunner: ContinuationRunner, @unchecked Sendable {
            private let lock = NSLock()
            var dispatched: [ScheduledContinuation] = []

            func send(_ continuation: ScheduledContinuation) async throws -> ContinuationDispatchResult {
                lock.lock()
                dispatched.append(continuation)
                lock.unlock()
                if case .t3NewThread = continuation.target {
                    return ContinuationDispatchResult(threadID: "new-thread-99")
                }
                return ContinuationDispatchResult(threadID: ContinuationPolicy.threadIDFromTarget(continuation.target))
            }
        }

        let url = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let runner = RecordingRunner()
        let store = ContinuationStore(storageURL: url, runner: runner)

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let first = store.schedule(
            providerID: "codex",
            target: .t3NewThread(projectID: "proj-1", projectName: "agent-trace", title: "Step 1"),
            sessionTitle: "Step 1",
            prompt: "Run step 1",
            trigger: .atTime(t0, waitForQuota: false)
        )
        let second = store.schedule(
            providerID: "codex",
            target: .sameThreadAs(parentItemID: first.id),
            sessionTitle: "Step 2",
            prompt: "Run step 2",
            trigger: .afterItem(parentID: first.id, condition: .threadCompleted, delaySeconds: 0)
        )

        #expect(store.hasCycle(adding: second.id, for: first.id))
        #expect(!store.hasCycle(adding: first.id, for: second.id))

        // Before t0: nothing fires.
        await store.evaluateDue(now: t0.addingTimeInterval(-10), sessionsOverride: [])
        #expect(runner.dispatched.isEmpty)

        // At t0: step 1 fires and resolves thread ID.
        await store.evaluateDue(now: t0, sessionsOverride: [])
        #expect(runner.dispatched.count == 1)
        #expect(store.items.first(where: { $0.id == first.id })?.resolvedThreadID == "new-thread-99")

        // Thread still working: step 2 waits.
        let working = AgentSession(
            id: "new-thread-99", providerID: "codex", model: nil, projectID: "proj-1",
            projectName: "agent-trace", title: "Step 1", state: .working,
            startedAt: t0, updatedAt: t0.addingTimeInterval(5), openURL: nil, isSubagent: false
        )
        await store.evaluateDue(now: t0.addingTimeInterval(10), sessionsOverride: [working])
        #expect(runner.dispatched.count == 1)

        // Thread completed: step 2 resolves .sameThreadAs -> .t3Thread(id: "new-thread-99") and fires!
        let completed = AgentSession(
            id: "new-thread-99", providerID: "codex", model: nil, projectID: "proj-1",
            projectName: "agent-trace", title: "Step 1", state: .completed,
            startedAt: t0, updatedAt: t0.addingTimeInterval(20), openURL: nil, isSubagent: false
        )
        await store.evaluateDue(now: t0.addingTimeInterval(25), sessionsOverride: [completed])
        #expect(runner.dispatched.count == 2)
        if case let .t3Thread(id) = runner.dispatched[1].target {
            #expect(id == "new-thread-99")
        } else {
            Issue.record("Expected resolved .t3Thread target for step 2")
        }
    }

    @Test("ScheduleCLI.applyBatch links aliases atomically")
    func cliBatchAliases() throws {
        let url = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let specs = [
            ScheduleCLI.BatchItemSpec(
                alias: "a",
                providerID: "codex",
                targetType: "t3NewThread",
                projectID: "proj-1",
                projectName: "agent-trace",
                title: "First",
                prompt: "Do A",
                triggerType: "atTime",
                at: "2026-12-26T06:00:00Z"
            ),
            ScheduleCLI.BatchItemSpec(
                alias: "b",
                providerID: "codex",
                targetType: "sameThreadAs",
                title: "Second",
                sameThreadAs: "$a",
                prompt: "Do B",
                triggerType: "afterItem",
                afterItem: "$a",
                condition: "threadCompleted"
            ),
        ]
        let created = try ScheduleCLI.applyBatch(specs: specs, storageURL: url)
        #expect(created.count == 2)
        #expect(created[1].parentID == created[0].id)
        if case let .sameThreadAs(parentID) = created[1].target {
            #expect(parentID == created[0].id)
        } else {
            Issue.record("Expected sameThreadAs target")
        }
    }
}
