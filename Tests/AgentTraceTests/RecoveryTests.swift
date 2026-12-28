import Foundation
import Testing
@testable import AgentTrace

struct RecoveryTests {
    @Test func dirtyAndUntrackedEditsInvalidateReviewedCheckout() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ args: String...) throws {
            _ = try #require(SharedCheckout.git(args, at: root.path))
        }
        try git("init", "-q")
        let tracked = root.appendingPathComponent("tracked")
        try Data("before".utf8).write(to: tracked)
        try git("add", "tracked")
        try git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgSign=false", "commit", "-qm", "fixture")
        try Data("dirty".utf8).write(to: tracked)
        let other = root.appendingPathComponent("new file")
        try Data("private contents".utf8).write(to: other)
        let first = try RecoverySource.snapshot(path: root.path)
        #expect(first.status.contains("new file"))
        #expect(!first.status.contains("private contents"))
        try Data("changed".utf8).write(to: other)
        let second = try RecoverySource.snapshot(path: root.path)
        #expect(first.changes != second.changes)
        try Data("dirty again".utf8).write(to: tracked)
        let third = try RecoverySource.snapshot(path: root.path)
        #expect(second.changes != third.changes)
        #expect(first.head == third.head)
    }
}

extension RecoveryTests {
    @Test func sourceResumptionAndConcurrentWriterBlockTransfer() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = SharedCheckout.canonical(root.path)
        _ = try #require(SharedCheckout.git(["init", "-q"], at: path))
        _ = try #require(SharedCheckout.git(["-c", "user.name=test", "-c", "user.email=test@example.invalid",
            "-c", "commit.gpgSign=false", "commit", "--allow-empty", "-qm", "start"], at: path))
        let dbRoot = root.appendingPathComponent(".git/test")
        try FileManager.default.createDirectory(at: dbRoot, withIntermediateDirectories: true)
        try Data("env".utf8).write(to: dbRoot.appendingPathComponent("environment-id"))
        let a = dbRoot.appendingPathComponent("a.sqlite").path
        let b = dbRoot.appendingPathComponent("b.sqlite").path
        func sql(_ db: String, _ query: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            process.arguments = [db, query]
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
        for db in [a,b] {
            try sql(db, """
            CREATE TABLE projection_projects(project_id, workspace_root, deleted_at);
            INSERT INTO projection_projects VALUES ('p','\(path)',NULL);
            CREATE TABLE orchestration_v2_projection_threads(thread_id, project_id, deleted_at, archived_at, payload_json);
            INSERT INTO orchestration_v2_projection_threads VALUES('t','p',NULL,NULL,'{}');
            CREATE TABLE orchestration_v2_projection_runs(run_id, status, ordinal, thread_id);
            CREATE TABLE orchestration_v2_projection_runtime_requests(thread_id,status);
            CREATE TABLE orchestration_v2_projection_subagents(thread_id,status,completion_delivery_state);
            INSERT INTO orchestration_v2_projection_runs VALUES('r','interrupted',1,'t');
            """)
        }
        let state = try RecoverySource.snapshot(path: path)
        var source = RecoverySource(provider: "codex", environment: "env", thread: "t", run: "r",
                                    head: state.head, changes: state.changes)
        let databases = ["codex": a, "codex-secondary": b]
        try source.validate(path: path, databases: databases)
        try sql(b, "UPDATE orchestration_v2_projection_runs SET status='running'")
        #expect(throws: (any Error).self) { try source.validate(path: path, databases: databases) }
        try sql(b, "UPDATE orchestration_v2_projection_runs SET status='completed'")
        try sql(a, "INSERT INTO orchestration_v2_projection_runs VALUES('later','completed',2,'t')")
        #expect(throws: (any Error).self) { try source.validate(path: path, databases: databases) }
        source.requiredServers = ["compiler"]
        #expect(throws: (any Error).self) { try source.validateTools(home: dbRoot, path: path) }
        try Data("[mcp_servers.compiler]\ncommand = \"fixture\"".utf8).write(to: dbRoot.appendingPathComponent("config.toml"))
        try source.validateTools(home: dbRoot, path: path)
        let project = T3ProjectRecord(id: "p", title: "same", workspaceRoot: path)
        let other = T3ProjectRecord(id: "q", title: "same", workspaceRoot: "/another")
        #expect(try RecoveryPreview.uniqueProject(path: path, projects: [project, other]) == project)
        #expect(throws: (any Error).self) { try RecoveryPreview.uniqueProject(path: path, projects: [project, project]) }
    }
}
