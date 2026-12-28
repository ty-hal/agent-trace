import Foundation
import Testing
@testable import AgentTrace

@Test func verifiedRecoveryTimingUsesFirstPassingCheck() throws {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let sha = String(repeating: "a", count: 40)
    var item = ScheduledContinuation(providerID: "fixture", target: .t3Thread(id: "t"),
        sessionTitle: "test", prompt: "private text", status: .sent, sentCount: 1)
    item.recoverySource = .init(provider: "codex", environment: "a", thread: "source", run: "old",
                                head: sha, changes: "", stoppedAt: start)
    item.attempts = [.init(environmentID: "b", threadID: "t", runID: "run", acceptedAt: start,
                           outcome: "completed", endedAt: start.addingTimeInterval(5))]
    #expect(RunReport(item).lastCheck == nil)
    #expect(RunReport(item).recoverySeconds == nil)
    let check = RunCheck(command: "make test", commit: sha, exitStatus: 0, checkedAt: start.addingTimeInterval(100))
    #expect(throws: (any Error).self) { try item.recordCheck(run: "other", check: check) }
    try item.recordCheck(run: "run", check: check)
    try item.recordCheck(run: "run", check: check)
    try item.recordCheck(run: "run", check: .init(command: "make test", commit: sha, exitStatus: 1,
                                                  checkedAt: start.addingTimeInterval(120)))
    #expect(item.attempts.first?.checks?.count == 2)
    let report = RunReport(item)
    #expect(report.lastCheck?.exitStatus == 1)
    #expect(report.state == "completed")
    #expect(report.recoverySeconds == 100)
    #expect(!String(decoding: try JSONEncoder().encode(report), as: UTF8.self).contains("private text"))
}
