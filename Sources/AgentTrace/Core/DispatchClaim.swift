import Foundation

struct DispatchClaim: Codable, Equatable, Sendable {
    let environmentID: String?
    let target: ContinuationTarget
    let startedAt: Date

    func reconcile(_ item: inout ScheduledContinuation, run: String, database: String) throws {
        guard let environmentID, T3CodeSessionSource.loadEnvironmentID(forDatabasePath: database) == environmentID,
              item.checkoutRunID == nil, item.claim == self,
              let thread = T3CodeSessionSource.lookup(dbPath: database, sql:
                "SELECT thread_id FROM orchestration_v2_projection_runs WHERE run_id=?", id: run),
              let requested = T3CodeSessionSource.lookup(dbPath: database, sql:
                "SELECT requested_at FROM orchestration_v2_projection_runs WHERE run_id=?", id: run),
              let date = ISO8601Timestamp.date(from: requested), date >= startedAt.addingTimeInterval(-1) else {
            throw ScheduleCLI.invalid("No matching run in the claimed environment and time range.")
        }
        switch target {
        case let .t3Thread(id) where id == thread: break
        case let .t3NewThread(project, _, _, _, _):
            guard T3CodeSessionSource.lookup(dbPath: database, sql:
                "SELECT project_id FROM orchestration_v2_projection_threads WHERE thread_id=?", id: thread) == project else {
                throw ScheduleCLI.invalid("The run belongs to a different project.")
            }
        default: throw ScheduleCLI.invalid("The claimed destination does not match that run.")
        }
        try item.sharedCheckout?.validate(target: .t3Thread(id: thread), db: database)
        item.claim = nil
        item.checkoutRunID = run
        item.resolvedThreadID = thread
        item.dispatchedAt = date
        item.lastSentAt = date
        item.sentCount += 1
        item.status = item.repeatOnReset ? .pending : .sent
        item.completedAt = item.repeatOnReset ? nil : date
        item.attempts.append(.init(environmentID: environmentID, threadID: thread, runID: run, acceptedAt: date))
    }
}
