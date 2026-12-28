import Foundation
import SQLite3
import Testing
@testable import AgentTrace

@Suite("SessionAuditLogger & RunMetrics")
struct SessionAuditLoggerTests {
    @Test("loadRunMetrics counts codegraph, rtk, read, edit, subagent, and compaction items")
    func loadRunMetricsFromSQLite() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-trace-metrics-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("statev2.sqlite").path
        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }

        let setup = """
        CREATE TABLE orchestration_v2_projection_turn_items (
            turn_item_id TEXT PRIMARY KEY,
            thread_id TEXT NOT NULL,
            run_id TEXT,
            type TEXT NOT NULL,
            payload_json TEXT NOT NULL
        );
        INSERT INTO orchestration_v2_projection_turn_items VALUES
            ('1', 't1', 'r1', 'command_execution', '{"input":"codegraph explore --no-color Foo"}'),
            ('2', 't1', 'r1', 'command_execution', '{"command":"rtk git status"}'),
            ('3', 't1', 'r1', 'dynamic_tool', '{"toolName":"Read"}'),
            ('4', 't1', 'r1', 'file_change', '{}'),
            ('5', 't1', 'r1', 'subagent', '{}'),
            ('6', 't1', 'r1', 'compaction', '{}'),
            ('7', 't1', 'r2', 'command_execution', '{"command":"codegraph node Bar"}');
        """
        #expect(sqlite3_exec(db, setup, nil, nil, nil) == SQLITE_OK)

        let run1 = T3CodeSessionSource.loadRunMetrics(dbPath: dbPath, threadID: "t1", runID: "r1")
        #expect(run1 == SessionRunMetrics(
            toolCalls: 4,
            commandCalls: 2,
            codegraphCalls: 1,
            rtkCalls: 1,
            readCalls: 1,
            editCalls: 1,
            subagentCalls: 1,
            compactions: 1
        ))
    }

    @Test("observeActiveSessions captures start snapshot and logs codegraph index, tokens, and metrics")
    @MainActor
    func logsEfficiencyFieldsAndQuotaDelta() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-trace-audit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let projectDir = dir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(
            at: projectDir.appendingPathComponent(".codegraph"),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(
            atPath: projectDir.appendingPathComponent(".codegraph/codegraph.db").path,
            contents: Data()
        )

        let logURL = dir.appendingPathComponent("session-audit.jsonl")
        let expectedMetrics = SessionRunMetrics(
            toolCalls: 5,
            commandCalls: 2,
            codegraphCalls: 1,
            rtkCalls: 1,
            readCalls: 2,
            editCalls: 1,
            subagentCalls: 0,
            compactions: 0
        )
        let logger = SessionAuditLogger(
            logURL: logURL,
            runMetricsLoader: { _, _ in expectedMetrics }
        )

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(42)
        let working = AgentSession(
            id: "thread-1",
            providerID: "antigravity",
            model: "gemini-4-neon",
            thinkingMode: "low",
            projectID: "p1",
            projectName: "quiver",
            projectPath: projectDir.path,
            title: "Test",
            state: .working,
            startedAt: start,
            updatedAt: start,
            openURL: nil,
            isSubagent: false,
            latestRunID: "run-1",
            contextUsage: SessionContextUsage(usedTokens: 12_000, maxTokens: 200_000)
        )
        let completed = AgentSession(
            id: "thread-1",
            providerID: "antigravity",
            model: "gemini-4-neon",
            thinkingMode: "low",
            projectID: "p1",
            projectName: "quiver",
            projectPath: projectDir.path,
            title: "Test",
            state: .completed,
            startedAt: start,
            updatedAt: end,
            openURL: nil,
            isSubagent: false,
            latestRunID: "run-1",
            contextUsage: SessionContextUsage(usedTokens: 24_000, maxTokens: 200_000)
        )

        let sessionStore = SessionStore.preview(sessions: [working])
        let usageStore = UsageStore.preview(states: [:], lastUpdated: start)

        logger.observeActiveSessions([working], sessionStore: sessionStore, usageStore: usageStore, enabled: true, now: start)
        await logger.record(transitions: [completed], sessionStore: sessionStore, usageStore: usageStore, enabled: true, now: end)

        let data = try Data(contentsOf: logURL)
        let entry = try JSONDecoder().decode(SessionAuditLogger.Entry.self, from: data)
        #expect(entry.schemaVersion == 2)
        #expect(entry.runID == "run-1")
        #expect(entry.thinkingMode == "low")
        #expect(entry.hasCodegraphIndex == true)
        #expect(entry.contextTokensUsed == 24_000)
        #expect(entry.contextTokensMax == 200_000)
        #expect(entry.toolCalls == 5)
        #expect(entry.codegraphCalls == 1)
        #expect(entry.rtkCalls == 1)
        #expect(entry.readCalls == 2)
        #expect(entry.editCalls == 1)
        #expect(entry.durationSeconds == 42)
    }
}
