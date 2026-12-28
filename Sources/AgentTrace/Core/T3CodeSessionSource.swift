import AppKit
import Foundation
import SQLite3

struct SessionSnapshot: Sendable {
    let sessions: [AgentSession]
    let failedProjectIDs: Set<String>
    var unavailable = false
}

protocol SessionSource: Sendable {
    func fetchSessions() async throws -> [AgentSession]
    func fetchSnapshot() async throws -> SessionSnapshot
}

extension SessionSource {
    func fetchSnapshot() async throws -> SessionSnapshot {
        SessionSnapshot(sessions: try await fetchSessions(), failedProjectIDs: [])
    }
}

enum T3CodeApp {
    static let appURL = URL(fileURLWithPath: "/Applications/T3 Code (Beta).app")
    static let bundleIdentifier = "com.t3tools.t3code"

    @MainActor
    static func open(_ url: URL) {
        let resolvedAppURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            ?? (FileManager.default.fileExists(atPath: appURL.path) ? appURL : nil)
        guard let resolvedAppURL else {
            NSWorkspace.shared.open(url)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: resolvedAppURL, configuration: configuration) { _, error in
            if let error {
                NSLog("AgentTrace: open in T3 Code failed: \(error.localizedDescription)")
                DispatchQueue.main.async { NSWorkspace.shared.open(url) }
            }
        }
    }
}

struct T3ProjectRecord: Equatable, Sendable {
    let id: String
    let title: String
    let workspaceRoot: String?
    var isSecondary = false
}

/// Read-only T3 Code session source: queries `statev2.sqlite` directly with `stat()` change detection.
final class T3CodeSessionSource: SessionSource, @unchecked Sendable {
    var commandTimeout: TimeInterval = 5
    static let secondary = T3CodeSessionSource(stateDatabasePath: CodexAccountSelection.secondaryT3Database,
                                               isSecondary: true)
    var stateDatabasePath: String
    private let isSecondary: Bool
    /// Only threads updated within this window (or currently running) are loaded.
    var recentWindow: TimeInterval = 2 * 60 * 60

    private struct FileStamp: Equatable {
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: Int64
        let inode: UInt64
    }

    private struct CacheState {
        var dbStamp: FileStamp?
        var walStamp: FileStamp?
        var snapshot: SessionSnapshot?
        var environmentID: String?
        var expiresAt = Date.distantPast
    }

    private let lock = NSLock()
    private var cache = CacheState()

    init(
        stateDatabasePath: String = T3CodeSessionSource.defaultStateDatabasePath(),
        recentWindow: TimeInterval = 2 * 60 * 60,
        isSecondary: Bool = false
    ) {
        self.stateDatabasePath = stateDatabasePath
        self.recentWindow = recentWindow
        self.isSecondary = isSecondary
    }

    static func defaultStateDatabasePath(
        environment: [String: String]? = nil
    ) -> String {
        let base = environment?["T3CODE_HOME"]?.nonBlank ?? CodexAccountSelection.primaryT3Home(environment: environment ?? ProcessInfo.processInfo.environment).path
        return (base as NSString).appendingPathComponent("userdata/statev2.sqlite")
    }

    func fetchSessions() async throws -> [AgentSession] {
        try await fetchSnapshot().sessions
    }

    func fetchSnapshot() async throws -> SessionSnapshot {
        fetchSnapshotSync(now: Date())
    }

    static func fetchSecondaryProjects() -> [T3ProjectRecord] {
        fetchProjects(dbPath: CodexAccountSelection.secondaryT3Database).map {
            T3ProjectRecord(id: $0.id, title: $0.title, workspaceRoot: $0.workspaceRoot, isSecondary: true)
        }
    }

    static func fetchProjects(
        dbPath: String = defaultStateDatabasePath()
    ) -> [T3ProjectRecord] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        let hasWorkspaceRoot = tableHasColumn(db: db, table: "projection_projects", column: "workspace_root")
        let workspaceColumn = hasWorkspaceRoot ? "workspace_root" : "NULL"
        let sql = """
        SELECT project_id, title, \(workspaceColumn)
        FROM projection_projects
        WHERE deleted_at IS NULL
        ORDER BY LOWER(COALESCE(title, project_id)) ASC
        """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return []
        }
        defer { sqlite3_finalize(statement) }

        var projects: [T3ProjectRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = columnText(statement, 0)
            guard !id.isEmpty else { continue }
            let rawTitle = columnText(statement, 1)
            let title = rawTitle.nonBlank ?? String(id.prefix(8))
            let workspaceRoot = columnText(statement, 2).nonBlank
            projects.append(T3ProjectRecord(id: id, title: title, workspaceRoot: workspaceRoot))
        }
        return projects
    }

    static func threadCheckout(dbPath: String, threadID: String) -> String? {
        let sql = """
        SELECT COALESCE(NULLIF(json_extract(t.payload_json, '$.worktreePath'), ''), p.workspace_root)
        FROM orchestration_v2_projection_threads t JOIN projection_projects p ON t.project_id = p.project_id
        WHERE t.thread_id = ? AND t.deleted_at IS NULL AND p.deleted_at IS NULL
        """
        if let path = lookup(dbPath: dbPath, sql: sql, id: threadID) { return path }
        let legacy = """
        SELECT COALESCE(NULLIF(t.worktree_path, ''), p.workspace_root)
        FROM projection_threads t JOIN projection_projects p ON t.project_id = p.project_id
        WHERE t.thread_id = ? AND t.deleted_at IS NULL AND p.deleted_at IS NULL
        """
        return lookup(dbPath: dbPath, sql: legacy, id: threadID)
    }

    static func scheduledRunOutcome(dbPath: String, runID: String) -> String? {
        let sql = """
        SELECT r.status
        FROM orchestration_v2_projection_runs r
        WHERE r.run_id = ?
          AND NOT EXISTS (
            SELECT 1 FROM orchestration_v2_projection_subagents s
            WHERE s.thread_id = r.thread_id
              AND (s.status IN ('pending', 'running', 'waiting')
                OR s.completion_delivery_state IN ('pending', 'claimed'))
          )
        """
        guard let status = lookup(dbPath: dbPath, sql: sql, id: runID),
              ["completed", "failed", "interrupted", "cancelled"].contains(status) else { return nil }
        let quotaSQL = """
        SELECT json_extract(payload_json, '$.failure.class')
        FROM orchestration_v2_projection_turn_items
        WHERE run_id = ? AND type = 'error'
        ORDER BY ordinal DESC LIMIT 1
        """
        if status == "failed", lookup(dbPath: dbPath, sql: quotaSQL, id: runID) == "usage_limit" {
            return "usage_limit"
        }
        return status
    }

    static func lookup(dbPath: String, sql: String, id: String) -> String? {
        var db: OpaquePointer?
        let status = sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil)
        defer { if let db { sqlite3_close(db) } }
        guard status == SQLITE_OK, let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt, 1, id, -1, transient) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnText(stmt, 0).nonBlank
    }

    func fetchSnapshotSync(now: Date) -> SessionSnapshot {
        let dbPath = stateDatabasePath
        let walPath = dbPath + "-wal"
        let dbStamp = Self.fileStamp(at: dbPath)
        func unavailable() -> SessionSnapshot {
            lock.lock()
            defer { lock.unlock() }
            cache.expiresAt = .distantPast
            return SessionSnapshot(sessions: (cache.snapshot?.sessions ?? []).map {
                var stale = $0
                stale.isStale = true
                return stale
            }, failedProjectIDs: [], unavailable: true)
        }
        guard let dbStamp else { return unavailable() }
        let walStamp = Self.fileStamp(at: walPath)
        let envID = Self.loadEnvironmentID(forDatabasePath: dbPath)
        lock.lock()
        if cache.dbStamp == dbStamp, cache.walStamp == walStamp, cache.environmentID == envID,
           cache.expiresAt > now, let cached = cache.snapshot {
            lock.unlock()
            return cached
        }
        lock.unlock()
        guard let sessions = loadSessionsFromSQLite(dbPath: dbPath, environmentID: envID, now: now) else {
            return unavailable()
        }
        let snapshot = SessionSnapshot(sessions: sessions, failedProjectIDs: [])

        lock.lock()
        cache.dbStamp = dbStamp
        cache.walStamp = walStamp
        cache.snapshot = snapshot
        cache.environmentID = envID
        cache.expiresAt = sessions.filter { $0.state != .working && $0.state != .waitingForInput }
            .compactMap { $0.updatedAt?.addingTimeInterval(recentWindow) }.min() ?? .distantFuture
        lock.unlock()

        return snapshot
    }

    private func loadSessionsFromSQLite(dbPath: String, environmentID: String?, now: Date) -> [AgentSession]? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        let projectPathColumn = Self.tableHasColumn(db: db, table: "projection_projects", column: "workspace_root")
            ? "p.workspace_root"
            : "NULL"
        let hasTurnItemsStatus = Self.tableHasColumn(
            db: db,
            table: "orchestration_v2_projection_turn_items",
            column: "status"
        )
        let activeTurnItemClause = hasTurnItemsStatus
            ? """
              OR EXISTS(
                  SELECT 1
                  FROM orchestration_v2_projection_turn_items item
                  WHERE item.thread_id = t.thread_id
                    AND item.run_id = r.run_id
                    AND item.status IN ('pending', 'running', 'waiting', 'in_progress')
              )
              """
            : ""
        let startColumn = Self.tableHasColumn(db: db, table: "orchestration_v2_projection_runs", column: "requested_at")
            ? "COALESCE(r.requested_at, t.created_at)" : "t.created_at"
        let cutoff = ISO8601Timestamp.string(from: now.addingTimeInterval(-recentWindow))
        let sql = """
        SELECT
            t.thread_id,
            t.project_id,
            p.title,
            \(projectPathColumn),
            t.title,
            COALESCE(t.provider_instance_id, t.default_provider),
            json_extract(t.payload_json, '$.modelSelection.model'),
            json_extract(t.payload_json, '$.modelSelection.options'),
            json_extract(t.payload_json, '$.lineage.parentThreadId'),
            \(startColumn),
            t.updated_at,
            r.run_id,
            CASE WHEN EXISTS(
                SELECT 1
                FROM orchestration_v2_projection_subagents task
                WHERE task.thread_id = t.thread_id
                  AND (task.status IN ('pending', 'running', 'waiting')
                    OR task.completion_delivery_state IN ('pending', 'claimed'))
            ) \(activeTurnItemClause) THEN 'running' ELSE r.status END AS effective_status,
            EXISTS(
                SELECT 1
                FROM orchestration_v2_projection_runtime_requests req
                WHERE req.thread_id = t.thread_id AND req.status = 'pending'
            ) AS waiting_for_input,
            CASE
                WHEN json_valid(pt.payload_json) THEN json_extract(pt.payload_json, '$.contextUsage.usedTokens')
                ELSE NULL
            END,
            CASE
                WHEN json_valid(pt.payload_json) THEN json_extract(pt.payload_json, '$.contextUsage.maxTokens')
                ELSE NULL
            END
        FROM orchestration_v2_projection_threads t
        INNER JOIN projection_projects p
            ON p.project_id = t.project_id AND p.deleted_at IS NULL
        LEFT JOIN orchestration_v2_projection_provider_threads pt
            ON pt.provider_thread_id = t.active_provider_thread_id
        LEFT JOIN orchestration_v2_projection_runs r
            ON r.thread_id = t.thread_id
            AND r.ordinal = (
                SELECT MAX(r2.ordinal)
                FROM orchestration_v2_projection_runs r2
                WHERE r2.thread_id = t.thread_id
            )
        WHERE t.deleted_at IS NULL
          AND t.archived_at IS NULL
          AND (effective_status IN ('queued', 'preparing', 'starting', 'running', 'waiting')
            OR waiting_for_input OR t.updated_at >= ?1)
        ORDER BY t.updated_at DESC
        """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, cutoff, -1, SQLITE_TRANSIENT)

        var sessions: [AgentSession] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { return nil }
            let threadID = Self.columnText(statement, 0)
            guard !threadID.isEmpty else { continue }
            let projectID = Self.columnText(statement, 1)
            let rawProjectTitle = Self.columnText(statement, 2)
            let projectName = rawProjectTitle.isEmpty
                ? (projectID.isEmpty ? "Project" : String(projectID.prefix(8)))
                : rawProjectTitle
            let projectPath = Self.columnText(statement, 3).nonBlank
            let rawTitle = Self.columnText(statement, 4)
            let providerRaw = Self.columnText(statement, 5)
            let modelRaw = Self.columnText(statement, 6)
            let modelOptionsJSON = Self.columnText(statement, 7)
            let thinkingMode = Self.extractThinkingMode(fromOptionsJSON: modelOptionsJSON)
            let parentThreadID = Self.columnText(statement, 8)
            let createdAtRaw = Self.columnText(statement, 9)
            let updatedAtRaw = Self.columnText(statement, 10)
            let runIDRaw = Self.columnText(statement, 11)
            let statusRaw = Self.columnText(statement, 12)
            let waitingForInput = sqlite3_column_int(statement, 13) != 0
            let contextUsedTokens = Self.columnInt(statement, 14)
            let contextMaxTokens = Self.columnInt(statement, 15)
            let contextUsage = SessionContextUsage(
                usedTokens: contextUsedTokens,
                maxTokens: contextMaxTokens,
                provenance: .measured
            )

            let openURL: URL? = environmentID.flatMap {
                URL(string: "https://app.t3.codes/threads/\($0)/\(threadID)")
            }

            sessions.append(AgentSession(
                id: threadID,
                providerID: isSecondary && providerRaw == CodexAccountSelection.primaryID
                    ? CodexAccountSelection.secondaryID : AgentSessionMapping.normalizeProviderID(providerRaw),
                model: modelRaw.nonBlank,
                thinkingMode: thinkingMode,
                projectID: projectID,
                projectName: projectName,
                projectPath: projectPath,
                title: rawTitle.nonBlank ?? "Untitled session",
                state: AgentSessionMapping.state(status: statusRaw.nonBlank, waitingForInput: waitingForInput),
                startedAt: ISO8601Timestamp.date(from: createdAtRaw),
                updatedAt: ISO8601Timestamp.date(from: updatedAtRaw),
                openURL: openURL,
                isSubagent: !parentThreadID.isEmpty,
                latestRunID: runIDRaw.nonBlank,
                contextUsage: contextUsage,
                environmentID: environmentID, databasePath: dbPath
            ))
        }
        return sessions
    }

    private static func fileStamp(at path: String) -> FileStamp? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return FileStamp(
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            size: st.st_size,
            inode: st.st_ino
        )
    }

    static func loadEnvironmentID(forDatabasePath dbPath: String) -> String? {
        let dir = (dbPath as NSString).deletingLastPathComponent
        let envPath = (dir as NSString).appendingPathComponent("environment-id")
        return try? String(contentsOfFile: envPath, encoding: .utf8).nonBlank
    }

    /// Reads aggregate tool-call counts for a completed thread/run from `orchestration_v2_projection_turn_items`.
    /// Called only on session completion (never during polling); returns `nil` if the DB is unavailable.
    static func loadRunMetrics(
        dbPath: String = defaultStateDatabasePath(),
        threadID: String,
        runID: String?
    ) -> SessionRunMetrics? {
        guard runID?.nonBlank != nil else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        let sql = """
        SELECT
            type,
            CASE WHEN json_valid(payload_json) THEN COALESCE(json_extract(payload_json, '$.command'), json_extract(payload_json, '$.input')) ELSE NULL END,
            CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.toolName') ELSE NULL END
        FROM orchestration_v2_projection_turn_items
        WHERE thread_id = ?1
          AND (?2 IS NULL OR run_id = ?2)
          AND type IN ('command_execution', 'dynamic_tool', 'file_change', 'file_search', 'web_search', 'subagent', 'compaction')
        """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, threadID, -1, SQLITE_TRANSIENT)
        if let runID, !runID.isEmpty {
            sqlite3_bind_text(statement, 2, runID, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 2)
        }

        var toolCalls = 0
        var commandCalls = 0
        var codegraphCalls = 0
        var rtkCalls = 0
        var readCalls = 0
        var editCalls = 0
        var subagentCalls = 0
        var compactions = 0

        while sqlite3_step(statement) == SQLITE_ROW {
            let itemType = columnText(statement, 0)
            let command = columnText(statement, 1).lowercased()
            let toolName = columnText(statement, 2).lowercased()

            switch itemType {
            case "command_execution":
                toolCalls += 1
                commandCalls += 1
                if Self.isCodegraphInvocation(command) { codegraphCalls += 1 }
                if command.contains("rtk") { rtkCalls += 1 }
            case "dynamic_tool":
                toolCalls += 1
                if toolName == "read" || toolName == "read_file" || toolName == "view_file" {
                    readCalls += 1
                } else if toolName == "edit" || toolName == "write" || toolName == "edit_file" || toolName == "write_file" {
                    editCalls += 1
                }
            case "file_change":
                toolCalls += 1
                editCalls += 1
            case "file_search":
                toolCalls += 1
                readCalls += 1
            case "web_search":
                toolCalls += 1
            case "subagent":
                subagentCalls += 1
            case "compaction":
                compactions += 1
            default:
                break
            }
        }

        return SessionRunMetrics(
            toolCalls: toolCalls,
            commandCalls: commandCalls,
            codegraphCalls: codegraphCalls,
            rtkCalls: rtkCalls,
            readCalls: readCalls,
            editCalls: editCalls,
            subagentCalls: subagentCalls,
            compactions: compactions
        )
    }

    static func isCodegraphInvocation(_ command: String) -> Bool {
        let separators = CharacterSet(charactersIn: ";&|\n")
        for segment in command.components(separatedBy: separators) {
            let tokens = segment
                .split(whereSeparator: { $0.isWhitespace })
                .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            var index = 0
            while index < tokens.count {
                let token = tokens[index]
                if token.contains("="), !token.hasPrefix("-") {
                    index += 1
                    continue
                }
                if token == "env" || token == "rtk" || token == "proxy" || token == "command" || token == "exec" {
                    index += 1
                    continue
                }
                break
            }
            guard index < tokens.count else { continue }
            let executable = (tokens[index] as NSString).lastPathComponent
            if executable == "codegraph" {
                return true
            }
        }
        return false
    }

    enum ProcessError: Error {
        case nonZeroExit(Int32)
        case timedOut
    }

    static func runProcess(executable: String, arguments: [String], timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let stdout = Pipe()
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice

            let box = OutputBox()
            let resumeBox = ResumeBox(continuation: continuation)
            let group = DispatchGroup()

            group.enter()
            process.terminationHandler = { proc in
                box.setExitStatus(proc.terminationStatus)
                group.leave()
            }

            do {
                try process.run()
            } catch {
                group.leave()
                resumeBox.finish(.failure(error))
                return
            }

            group.enter()
            DispatchQueue.global(qos: .utility).async {
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                box.setData(data)
                group.leave()
            }

            let timeoutWork = DispatchWorkItem {
                if process.isRunning {
                    process.terminate()
                    resumeBox.finish(.failure(ProcessError.timedOut))
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutWork)

            group.notify(queue: DispatchQueue.global(qos: .utility)) {
                timeoutWork.cancel()
                let (data, status) = box.snapshot()
                if status == 0 {
                    resumeBox.finish(.success(data))
                } else {
                    resumeBox.finish(.failure(ProcessError.nonZeroExit(status)))
                }
            }
        }
    }

    private static func extractThinkingMode(fromOptionsJSON raw: String) -> String? {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            return nil
        }
        let keys: Set<String> = ["thought_level", "reasoning_effort", "reasoningEffort", "thinking_level", "thinking"]
        for item in items {
            if let id = item["id"] as? String, keys.contains(id),
               let value = item["value"] as? String, !value.isEmpty
            {
                return value
            }
        }
        return nil
    }

    private static func tableHasColumn(db: OpaquePointer, table: String, column: String) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if columnText(statement, 1) == column { return true }
        }
        return false
    }

    private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard let cString = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: cString)
    }

    private static func columnInt(_ statement: OpaquePointer, _ index: Int32) -> Int? {
        guard sqlite3_column_type(statement, index) == SQLITE_INTEGER else { return nil }
        return Int(sqlite3_column_int64(statement, index))
    }

    private final class OutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var exitStatus: Int32 = 0

        func setData(_ data: Data) {
            lock.lock()
            self.data = data
            lock.unlock()
        }

        func setExitStatus(_ status: Int32) {
            lock.lock()
            self.exitStatus = status
            lock.unlock()
        }

        func snapshot() -> (Data, Int32) {
            lock.lock()
            defer { lock.unlock() }
            return (data, exitStatus)
        }
    }

    private final class ResumeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        private let continuation: CheckedContinuation<Data, Error>

        init(continuation: CheckedContinuation<Data, Error>) {
            self.continuation = continuation
        }

        func finish(_ result: Result<Data, Error>) {
            lock.lock()
            defer { lock.unlock() }
            guard !resumed else { return }
            resumed = true
            continuation.resume(with: result)
        }
    }
}
