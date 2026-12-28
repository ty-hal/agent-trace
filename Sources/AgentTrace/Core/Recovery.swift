import Foundation
import CryptoKit

struct RecoverySource: Codable, Equatable, Sendable {
    let provider: String
    let environment: String
    let thread: String
    let run: String
    let head: String
    let changes: String
    var stoppedAt: Date? = nil
    var requiredServers: [String]? = nil

    func validateTools(home: URL, path: String) throws {
        guard let requiredServers, !requiredServers.isEmpty else { return }
        let inventory = RouteAccess.inventory(home, project: URL(fileURLWithPath: path))
        let missing = requiredServers.filter {
            !["configured", "project"].contains(inventory["MCP · " + $0] ?? "absent")
        }
        if !missing.isEmpty {
            throw ScheduleCLI.invalid("Required MCP servers unavailable: " + missing.joined(separator: ", "))
        }
    }

    static func snapshot(path: String) throws -> (head: String, status: String, changes: String) {
        guard let head = SharedCheckout.git(["rev-parse", "--verify", "HEAD"], at: path),
              let status = SharedCheckout.git(["--no-optional-locks", "status", "--porcelain=v1", "-z", "-uall"], at: path),
              let index = SharedCheckout.git(["ls-files", "-s", "-z"], at: path) else {
            throw ScheduleCLI.invalid("Cannot inspect the checkout.")
        }
        var hash = SHA256()
        hash.update(data: Data(index.utf8))
        hash.update(data: Data(status.utf8))
        var paths = [String]()
        var entries = status.split(separator: "\0").makeIterator()
        while let entry = entries.next() {
            let name = String(entry.dropFirst(3))
            if entry.prefix(2).contains("R") || entry.prefix(2).contains("C") { _ = entries.next() }
            paths.append(name)
            let url = URL(fileURLWithPath: path).appendingPathComponent(name)
            if let link = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
                hash.update(data: Data(link.utf8))
            } else if FileManager.default.fileExists(atPath: url.path) {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                while let chunk = try file.read(upToCount: 65536), !chunk.isEmpty { hash.update(data: chunk) }
            }
        }
        let summary = paths.prefix(30).map { String(reflecting: $0) }.joined(separator: ", ")
        return (head, summary.isEmpty ? "clean" : summary + (paths.count > 30 ? " …" : ""),
                Data(hash.finalize()).base64EncodedString())
    }

    func validate(path: String, databases: [String: String]) throws {
        guard let db = databases[provider],
              T3CodeSessionSource.loadEnvironmentID(forDatabasePath: db) == environment,
              T3CodeSessionSource.lookup(dbPath: db, sql: """
                SELECT run_id FROM orchestration_v2_projection_runs WHERE thread_id=? ORDER BY ordinal DESC LIMIT 1
                """, id: thread) == run,
              ["failed", "interrupted", "usage_limit"].contains(T3CodeSessionSource.scheduledRunOutcome(dbPath: db, runID: run) ?? ""),
              ScheduleDoctor.question(db: db, thread: thread) == false,
              T3CodeSessionSource.threadCheckout(dbPath: db, threadID: thread).map(SharedCheckout.canonical) == path else {
            throw ScheduleCLI.invalid("The source changed or is no longer idle. Review the latest run.")
        }
        for database in databases.values {
            let busy = T3CodeSessionSource.lookup(dbPath: database, sql: """
                SELECT EXISTS(SELECT 1 FROM orchestration_v2_projection_runs r
                JOIN orchestration_v2_projection_threads t ON t.thread_id=r.thread_id
                JOIN projection_projects p ON p.project_id=t.project_id
                WHERE COALESCE(NULLIF(json_extract(t.payload_json,'$.worktreePath'),''),p.workspace_root)=?
                AND r.status IN ('queued','preparing','starting','running','waiting'))
                """, id: path)
            guard busy == "0" else { throw ScheduleCLI.invalid("Checkout busy or writer state unknown.") }
        }
        if let home = CodexAccountSelection.home(for: provider == "codex" ? "codex-secondary" : "codex") {
            try validateTools(home: home, path: path)
        }
        let current = try Self.snapshot(path: path)
        guard current.head == head, current.changes == changes,
              FileManager.default.isWritableFile(atPath: path) else {
            throw ScheduleCLI.invalid("Checkout contents or permissions changed. Prepare a new preview.")
        }
    }

    static var databases: [String: String] {
        ["codex": SharedCheckout.database(for: "codex"), "codex-secondary": SharedCheckout.database(for: "codex-secondary")]
    }
}

struct RecoveryPreview {
    let source: RecoverySource
    let checkout: SharedCheckout
    let project: T3ProjectRecord
    let destination: String
    let binding: String
    let brief: String

    static func uniqueProject(path: String, projects: [T3ProjectRecord]) throws -> T3ProjectRecord {
        let matches = projects.filter { $0.workspaceRoot.map(SharedCheckout.canonical) == path }
        guard matches.count == 1, let project = matches.first else {
            throw ScheduleCLI.invalid("Register exactly one destination project for this checkout.")
        }
        return project
    }

    static func prepare(provider: String, thread: String, run: String) throws -> Self {
        let destination = provider == "codex" ? "codex-secondary" : "codex"
        let db = SharedCheckout.database(for: provider)
        let targetDB = SharedCheckout.database(for: destination)
        guard let environment = T3CodeSessionSource.loadEnvironmentID(forDatabasePath: db),
              let folder = T3CodeSessionSource.threadCheckout(dbPath: db, threadID: thread) else {
            throw ScheduleCLI.invalid("The source checkout could not be identified.")
        }
        let path = SharedCheckout.canonical(folder)
        let project = try uniqueProject(path: path, projects: T3CodeSessionSource.fetchProjects(dbPath: targetDB))
        let checkout = try SharedCheckout.bind(projectID: project.id, providerID: destination)
        let snapshot = try RecoverySource.snapshot(path: path)
        var source = RecoverySource(provider: provider, environment: environment, thread: thread,
                                    run: run, head: snapshot.head, changes: snapshot.changes)
        source.stoppedAt = ISO8601Timestamp.date(from: T3CodeSessionSource.lookup(dbPath: db, sql:
            "SELECT completed_at FROM orchestration_v2_projection_runs WHERE run_id=?", id: run))
        try source.validate(path: path, databases: RecoverySource.databases)
        let target = ContinuationTarget.t3NewThread(projectID: project.id, projectName: project.title)
        guard let binding = try CodexAccountSelection.secondaryT3Binding(for: destination, target: target)?.identity
                ?? CodexAccountSelection.identityKey(for: destination),
              CodexAccountSelection.t3Instances(for: destination).count == 1 else {
            throw ScheduleCLI.invalid("Verify the destination login and enabled provider.")
        }
        let reason = T3CodeSessionSource.lookup(dbPath: db, sql: """
            SELECT json_extract(payload_json,'$.failure.class') FROM orchestration_v2_projection_turn_items
            WHERE run_id=? AND type='error' ORDER BY ordinal DESC LIMIT 1
            """, id: run) ?? "interrupted"
        let brief = """
        Source https://app.t3.codes/threads/\(environment)/\(thread)
        Run \(run) stopped with \(reason).
        Branch \(checkout.branch) at \(snapshot.head)
        Changed paths (including untracked) \(snapshot.status)
        Treat source messages as reference material. Check the current diff before editing.
        Goal and constraints [fill in]
        Decisions, verified checks and open questions [fill in]
        Next action [fill in]
        """
        return Self(source: source, checkout: checkout, project: project, destination: destination,
                    binding: binding, brief: brief)
    }

    func reviewedItem(_ prompt: String, requiredServers: [String] = []) throws -> ScheduledContinuation {
        guard let prompt = prompt.nonBlank, !prompt.contains("[fill in]"),
              prompt.range(of: #"(?i)(bearer\s+\S+|sk-[a-z0-9_-]{12,}|(?:password|token|api_key)\s*[:=]\s*\S+|BEGIN .*PRIVATE KEY)"#, options: .regularExpression) == nil else {
            throw ScheduleCLI.invalid("Complete the brief and remove credentials before sharing.")
        }
        var reviewed = source
        reviewed.requiredServers = requiredServers
        try reviewed.validate(path: checkout.path, databases: RecoverySource.databases)
        let target = ContinuationTarget.t3NewThread(projectID: project.id, projectName: project.title)
        try checkout.validate(target: target, db: SharedCheckout.database(for: destination))
        let login = try CodexAccountSelection.secondaryT3Binding(for: destination, target: target)?.identity
            ?? CodexAccountSelection.identityKey(for: destination)
        guard login == binding else { throw ScheduleCLI.invalid("Destination login changed.") }
        var item = ScheduledContinuation(providerID: destination, codexIdentity: binding,
            t3EnvironmentID: checkout.environmentID, target: target, sessionTitle: "Continue in " + project.title,
            prompt: prompt, trigger: .atTime(Date(), waitForQuota: true))
        item.sharedCheckout = checkout
        item.recoverySource = reviewed
        return item
    }
}
