import Foundation
import Testing
@testable import AgentTrace

@Test func migrateAndRollbackCheckoutConflict() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("queue.json")
    let db = root.appendingPathComponent("queue.sqlite")
    var item = ScheduledContinuation(providerID: "fixture", target: .t3Thread(id: "fixture"), sessionTitle: "saved")
    item.holdsCheckout = true
    item.sharedCheckout = .init(path: "/fixture", branch: "main", environmentID: "e", gitDirectoryID: "id")
    try ContinuationStore.write([item], to: legacy)
    let bytes = try Data(contentsOf: legacy)
    #expect(try ScheduleDatabase.migrate(legacy) == 1)
    #expect(try Data(contentsOf: legacy.appendingPathExtension("pre-migration")) == bytes)
    #expect(throws: (any Error).self) { try ContinuationStore.read(from: legacy) }
    let saved = try ScheduleDatabase.read(db)
    #expect(saved.map(\.id) == [item.id])
    var collision = ScheduledContinuation(providerID: "fixture", target: .t3Thread(id: "other"), sessionTitle: "conflict")
    collision.holdsCheckout = true
    collision.sharedCheckout = item.sharedCheckout
    #expect(throws: (any Error).self) { try ScheduleDatabase.write([item, collision], to: db) }
    #expect(try ScheduleDatabase.read(db) == saved)
}
