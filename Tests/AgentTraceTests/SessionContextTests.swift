import Foundation
import SQLite3
import Testing
@testable import AgentTrace

@Suite("SessionContextTests")
struct SessionContextTests {
    @Test("Formats known and unknown context limits cleanly")
    func testCompactLabelFormatting() {
        let withLimit = SessionContextUsage(usedTokens: 48_400, maxTokens: 128_000)
        #expect(withLimit?.compactLabel == "48k / 128k")

        let millionLimit = SessionContextUsage(usedTokens: 57_208, maxTokens: 1_048_576)
        #expect(millionLimit?.compactLabel == "57k / 1M")

        let unknownLimit = SessionContextUsage(usedTokens: 48_400, maxTokens: nil)
        #expect(unknownLimit?.compactLabel == "48k")

        let zeroLimitTreatedAsUnknown = SessionContextUsage(usedTokens: 950, maxTokens: 0)
        #expect(zeroLimitTreatedAsUnknown?.compactLabel == "950")
        #expect(zeroLimitTreatedAsUnknown?.maxTokens == nil)

        #expect(SessionContextUsage(usedTokens: 0, maxTokens: 128_000) == nil)
        #expect(SessionContextUsage(usedTokens: -10, maxTokens: 128_000) == nil)
        #expect(SessionContextUsage(usedTokens: nil, maxTokens: 128_000) == nil)
    }

    @Test("Reads measured context usage from WAL SQLite and handles missing/malformed rows")
    func testT3SQLiteContextUsageAndWALInvalidation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agenttrace-ctx-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("statev2.sqlite")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        guard let db else { return }
        defer { sqlite3_close(db) }

        let nowISO = ISO8601Timestamp.string(from: Date())
        let setupSQL = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE projection_projects (
            project_id TEXT PRIMARY KEY,
            title TEXT,
            deleted_at TEXT
        );
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT PRIMARY KEY,
            project_id TEXT,
            title TEXT,
            default_provider TEXT,
            provider_instance_id TEXT,
            active_provider_thread_id TEXT,
            created_at TEXT,
            updated_at TEXT,
            archived_at TEXT,
            deleted_at TEXT,
            payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT PRIMARY KEY,
            thread_id TEXT,
            payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runs (
            run_id TEXT PRIMARY KEY,
            thread_id TEXT,
            ordinal INTEGER,
            status TEXT
        );
        CREATE TABLE orchestration_v2_projection_runtime_requests (
            thread_id TEXT,
            status TEXT
        );

        CREATE TABLE orchestration_v2_projection_subagents (
            thread_id TEXT,
            status TEXT,
            completion_delivery_state TEXT
        );

        INSERT INTO projection_projects VALUES ('proj-1', 'agenttrace', NULL);

        INSERT INTO orchestration_v2_projection_threads VALUES
            ('t-ag', 'proj-1', 'AG Thread', 'antigravity', 'antigravity', 'pt-ag', '\(nowISO)', '\(nowISO)', NULL, NULL, '{"modelSelection":{"model":"gemini-4-neon-low"}}'),
            ('t-cx', 'proj-1', 'Codex Unknown Limit', 'codex', 'codex', 'pt-cx', '\(nowISO)', '\(nowISO)', NULL, NULL, '{"modelSelection":{"model":"gpt-5.4"}}'),
            ('t-bad', 'proj-1', 'Malformed Payload', 'codex', 'codex', 'pt-bad', '\(nowISO)', '\(nowISO)', NULL, NULL, '{}');

        INSERT INTO orchestration_v2_projection_provider_threads VALUES
            ('pt-ag', 't-ag', '{"contextUsage":{"usedTokens":57208,"maxTokens":1048576}}'),
            ('pt-cx', 't-cx', '{"contextUsage":{"usedTokens":48000}}'),
            ('pt-bad', 't-bad', '{not-valid-json');

        INSERT INTO orchestration_v2_projection_runs VALUES
            ('r-1', 't-ag', 1, 'running'),
            ('r-2', 't-cx', 1, 'completed'),
            ('r-4', 't-cx', 2, 'queued'),
            ('r-3', 't-bad', 1, 'completed');
        INSERT INTO orchestration_v2_projection_runtime_requests VALUES ('t-bad', 'pending');
        """
        #expect(sqlite3_exec(db, setupSQL, nil, nil, nil) == SQLITE_OK)

        let source = T3CodeSessionSource(stateDatabasePath: dbURL.path)
        let first = try await source.fetchSessions()
        let byID = Dictionary(uniqueKeysWithValues: first.map { ($0.id, $0) })

        #expect(byID["t-ag"]?.contextUsage == SessionContextUsage(usedTokens: 57_208, maxTokens: 1_048_576))
        #expect(byID["t-ag"]?.contextUsage?.compactLabel == "57k / 1M")
        #expect(byID["t-cx"]?.contextUsage == SessionContextUsage(usedTokens: 48_000, maxTokens: nil))
        #expect(byID["t-cx"]?.contextUsage?.compactLabel == "48k")
        #expect(byID["t-bad"]?.contextUsage == nil)
        #expect(byID["t-bad"]?.state == .waitingForInput)
        #expect(byID["t-cx"]?.state == .working)
        #expect(byID["t-cx"]?.latestRunID == "r-4")

        // Mutate in WAL mode (new context usage & model limit) and verify cache invalidates
        let updateSQL = """
        UPDATE orchestration_v2_projection_runtime_requests SET status = 'resolved';
        INSERT INTO orchestration_v2_projection_subagents VALUES ('t-bad', 'completed', 'claimed');
        UPDATE orchestration_v2_projection_provider_threads
        SET payload_json = '{"contextUsage":{"usedTokens":130691,"maxTokens":475000}}'
        WHERE provider_thread_id = 'pt-cx';
        """
        #expect(sqlite3_exec(db, updateSQL, nil, nil, nil) == SQLITE_OK)

        let second = try await source.fetchSessions()
        #expect(second.first { $0.id == "t-bad" }?.state == .working)
        #expect(sqlite3_exec(db, "UPDATE orchestration_v2_projection_subagents SET completion_delivery_state = 'delivered'", nil, nil, nil) == SQLITE_OK)
        let settled = try await source.fetchSessions()
        #expect(settled.first { $0.id == "t-bad" }?.state == .completed)
        let updatedCX = second.first { $0.id == "t-cx" }
        #expect(updatedCX?.contextUsage == SessionContextUsage(usedTokens: 130_691, maxTokens: 475_000))
        #expect(updatedCX?.contextUsage?.compactLabel == "131k / 475k")
        let aged = source.fetchSnapshotSync(now: Date().addingTimeInterval(3 * 3600))
        #expect(aged.sessions.map(\.id).sorted() == ["t-ag", "t-cx"])
        #expect(sqlite3_exec(db, "DROP TABLE orchestration_v2_projection_runs", nil, nil, nil) == SQLITE_OK)
        let stale = try await source.fetchSnapshot()
        #expect(stale.unavailable)
        #expect(stale.sessions.count == aged.sessions.count)
        #expect(stale.sessions.allSatisfy { $0.isStale })
    }

    @Test("Missing database returns empty snapshot safely")
    func testMissingDatabaseReturnsEmpty() async throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("does-not-exist-\(UUID().uuidString).sqlite").path
        let source = T3CodeSessionSource(stateDatabasePath: missing)
        let sessions = try await source.fetchSessions()
        #expect(sessions.isEmpty)
    }
}
