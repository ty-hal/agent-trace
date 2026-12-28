import Foundation
import Testing
@testable import AgentTrace

@MainActor
struct QueueTransactionTests {
    @Test func staleWriterAndMalformedQueueCannotOverwriteSavedWork() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("queue.json")
        let store = ContinuationStore(storageURL: url)
        let item = store.schedule(providerID: "fixture", target: .t3Thread(id: "fixture"),
            sessionTitle: "Saved", isPaused: true)
        let original = try QueuePersistence.read(url: url)
        try QueuePersistence.compareAndSwap(expected: original, updated: [], url: url)
        store.resume(id: item.id)
        #expect(store.persistenceError != nil)
        #expect(try QueuePersistence.read(url: url).isEmpty)
        store.reloadFromDisk()
        #expect(store.persistenceError == nil)
        #expect(store.items.isEmpty)
        try Data("corrupt".utf8).write(to: url)
        store.reloadFromDisk()
        #expect(store.persistenceError != nil)
        #expect(throws: (any Error).self) { try store.saveScheduledMessages([item], editing: nil) }
        #expect(try Data(contentsOf: url) == Data("corrupt".utf8))
    }

    @Test func mixedDependencyCycleIsRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("queue.json")
        let batch = """
        [{"alias":"a","targetType":"sameThreadAs","sameThreadAs":"$b","prompt":"A","triggerType":"onQuotaReset"},
         {"alias":"b","targetType":"t3Thread","threadID":"t","prompt":"B","triggerType":"afterItem","afterItem":"$a"}]
        """
        let specs = try JSONDecoder().decode([ScheduleCLI.BatchItemSpec].self, from: Data(batch.utf8))
        #expect(throws: (any Error).self) { try ScheduleCLI.applyBatch(specs: specs, storageURL: url) }
        #expect(try QueuePersistence.read(url: url).isEmpty)
    }
}

extension QueueTransactionTests {
    @Test func appEditRacesTwoCLIProcesses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = root.appendingPathComponent("queue.sqlite")
        let store = ContinuationStore(storageURL: storage)
        let initial = store.schedule(providerID: "fixture", target: .t3Thread(id: "existing"),
                                     sessionTitle: "Existing", isPaused: true)
        let ids = [UUID(), UUID()]
        let processes = try ids.map { id in
            let file = root.appendingPathComponent(id.uuidString)
            let input = """
            [{"requestID":"\(id)","providerID":"fixture","targetType":"t3Thread","threadID":"fixture",
              "prompt":"test","triggerType":"atTime","at":"2099-01-01T00:00:00Z","isPaused":true}]
            """
            try Data(input.utf8).write(to: file)
            let child = Process()
            child.executableURL = URL(fileURLWithPath: ".build/debug/AgentTrace")
            child.arguments = ["--schedule", "batch", "--file", file.path, "--storage", storage.path, "--json"]
            child.standardOutput = FileHandle.nullDevice
            try child.run()
            return child
        }
        store.resume(id: initial.id)
        for child in processes {
            child.waitUntilExit()
            #expect(child.terminationStatus == 0)
        }
        let rows = try QueuePersistence.read(url: storage)
        #expect(Set(rows.map(\.id)) == Set(ids + [initial.id]))
        let saved = try #require(rows.first { $0.id == initial.id })
        #expect(saved.isPaused == (store.persistenceError != nil))
    }
}
