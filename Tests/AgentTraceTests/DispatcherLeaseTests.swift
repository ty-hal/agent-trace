import Foundation
import Testing
@testable import AgentTrace

@Test func dispatcherLeaseAllowsOneOwnerAndReleasesOnExit() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var owner = try DispatcherLease(directory: directory)
    try #require(owner != nil)
    try withExtendedLifetime(owner) {
        let duplicate = try DispatcherLease(directory: directory)
        #expect(duplicate == nil)
        let unrelated = try DispatcherLease(directory: directory.appendingPathComponent("other"))
        #expect(unrelated != nil)
    }
    owner = nil
    let successor = try DispatcherLease(directory: directory)
    #expect(successor != nil)
}
