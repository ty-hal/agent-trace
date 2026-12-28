import Foundation

/// Caller-supplied evidence from a check harness. Never execute logged commands.
struct RunCheck: Codable, Equatable, Sendable {
    let command: String
    let commit: String
    let exitStatus: Int
    let checkedAt: Date
}

extension ScheduledContinuation {
    mutating func recordCheck(run: String, check: RunCheck) throws {
        guard let index = attempts.firstIndex(where: { $0.runID == run }),
              check.checkedAt >= attempts[index].acceptedAt,
              check.checkedAt <= Date().addingTimeInterval(60),
              check.commit.range(of: #"^(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{64})$"#, options: .regularExpression) != nil,
              check.command.nonBlank != nil, check.command.count <= 200,
              !check.command.contains("\n"), (0...255).contains(check.exitStatus) else {
            throw ScheduleCLI.invalid("Check requires an exact run, full commit ID, command, exit code and valid time.")
        }
        var checks = attempts[index].checks ?? []
        if !checks.contains(check) { checks.append(check) }
        attempts[index].checks = checks.sorted { $0.checkedAt < $1.checkedAt }
    }
}

struct RunReport: Encodable {
    let scheduleID: UUID
    let provider: String
    let state: String
    let threadURL: String?
    let runID: String?
    let attempts: Int
    let lastCheck: RunCheck?
    let recoverySeconds: Int?
    let queueDelaySeconds: Int?
    let missingReceipt: Bool

    init(_ item: ScheduledContinuation) {
        scheduleID = item.id
        provider = item.providerID
        attempts = item.attempts.count
        let last = item.attempts.last
        runID = last?.runID
        lastCheck = last?.checks?.last
        missingReceipt = item.claim != nil || (item.sentCount > 0 && runID == nil)
        if let environment = last?.environmentID, let thread = last?.threadID {
            threadURL = "https://app.t3.codes/threads/\(environment)/\(thread)"
        } else { threadURL = nil }
        if let first = item.attempts.first, let deadline = item.trigger.fireAfter, attempts == 1 {
            queueDelaySeconds = max(0, Int(first.acceptedAt.timeIntervalSince(deadline)))
        } else { queueDelaySeconds = nil }
        if let stopped = item.recoverySource?.stoppedAt,
           let passed = item.attempts.flatMap({ $0.checks ?? [] }).filter({ $0.exitStatus == 0 }).map(\.checkedAt).min() {
            recoverySeconds = max(0, Int(passed.timeIntervalSince(stopped)))
        } else { recoverySeconds = nil }
        if item.claim != nil { state = "uncertain" }
        else if item.isPaused && item.status == .pending { state = "paused" }
        else if let run = item.checkoutRunID {
            let db = SharedCheckout.database(for: item.providerID)
            if let thread = last?.threadID, ScheduleDoctor.question(db: db, thread: thread) == true {
                state = "waiting"
            } else {
                let status = T3CodeSessionSource.lookup(dbPath: db, sql:
                    "SELECT status FROM orchestration_v2_projection_runs WHERE run_id=?", id: run)
                state = status == "running" ? "running" : "accepted"
            }
        } else if item.status == .pending { state = "pending" }
        else if let outcome = last?.outcome { state = outcome }
        else {
            switch item.status {
            case .cancelled: state = "cancelled"
            case .failed: state = "failed"
            case .running: state = "uncertain"
            default: state = "unverified"
            }
        }
    }
}
