import Foundation
import Testing
@testable import AgentTrace

@MainActor
struct DispatchPauseTests {
    private final class Gate {
        var paused = false
        weak var store: ContinuationStore?
    }

    private actor Runner: ContinuationRunner {
        let prepareAction: @MainActor @Sendable () -> Void
        var sends = 0

        init(_ prepareAction: @escaping @MainActor @Sendable () -> Void) {
            self.prepareAction = prepareAction
        }

        func prepare(_ continuation: ScheduledContinuation) async throws {
            await prepareAction()
        }

        func send(_ continuation: ScheduledContinuation) async throws -> ContinuationDispatchResult {
            sends += 1
            return .init(threadID: "fixture", runID: "receipt")
        }
    }

    @Test(arguments: [true, false])
    func pauseBeforeOrDuringPreparation(initiallyPaused: Bool) async throws {
        let gate = Gate()
        gate.paused = initiallyPaused
        let runner = Runner { gate.paused = true }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContinuationStore(dispatchPaused: { gate.paused },
            storageURL: directory.appendingPathComponent("queue.json"), runner: runner)
        let item = store.schedule(providerID: "fixture", target: .t3Thread(id: "fixture"),
            sessionTitle: "Pause test", trigger: .atTime(Date(), waitForQuota: false))
        await store.evaluateDue()
        #expect(await runner.sends == 0)
        #expect(store.pendingItems.map(\.id) == [item.id])
        await store.runNow(id: item.id)
        #expect(await runner.sends == 1)
    }

    @Test func editDuringPreparationInvalidatesSend() async throws {
        let gate = Gate()
        let runner = Runner {
            guard let store = gate.store, var edit = store.pendingItems.first else {
                Issue.record("Missing schedule during preparation")
                return
            }
            edit.prompt = "Revised instructions"
            edit.trigger = .atTime(Date().addingTimeInterval(3600), waitForQuota: false)
            do { try store.saveScheduledMessages([edit], editing: edit.id) }
            catch { Issue.record(error) }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContinuationStore(storageURL: directory.appendingPathComponent("queue.json"), runner: runner)
        gate.store = store
        _ = store.schedule(providerID: "fixture", target: .t3Thread(id: "fixture"),
            sessionTitle: "Edit test", prompt: "Old instructions", trigger: .atTime(Date(), waitForQuota: false))
        await store.evaluateDue()
        #expect(await runner.sends == 0)
        #expect(store.pendingItems.first?.prompt == "Revised instructions")
    }
}
