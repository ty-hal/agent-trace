import Foundation
import Testing
@testable import AgentTrace

struct RouteAccessTests {
    @Test func comparisonHandlesQuotedServersAndBrokenLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let skills = root.appendingPathComponent("skills")
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: skills.appendingPathComponent("missing"),
                                                  withDestinationURL: root.appendingPathComponent("absent"))
        let config = """
        [mcp_servers."my.server"]
        enabled = false
        [mcp_servers."my.server".env]
        TOKEN = "fixture-secret"
        """
        try Data(config.utf8).write(to: root.appendingPathComponent("config.toml"))
        let rows = RouteAccess.compare(primary: root, secondary: root.appendingPathComponent("missing"))
        #expect(rows.contains(.init(name: "MCP · my.server", primary: "disabled", secondary: "absent")))
        #expect(rows.contains(.init(name: "Skill · missing", primary: "unavailable", secondary: "absent")))
        #expect(!String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("fixture-secret"))
    }

    @MainActor @Test func undoRefusesInterveningEditsAndMissingBackup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent(".codex_secondary")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let config = home.appendingPathComponent("config.toml")
        let original = """
        approval_policy = "never"
        [mcp_servers.test]
        command = "fixture"
        [mcp_servers.test.env]
        KEY = "value"
        [profiles.other]
        approval_policy = "never"
        """
        try Data(original.utf8).write(to: config)
        let store = AccessAuditStore(homeDir: root, backupDirectory: root.appendingPathComponent("backups"))
        store.scanNow()
        let server = try #require(store.grants.first { $0.kind == .mcpServer })
        try store.revoke(server)
        let edited = try String(contentsOf: config, encoding: .utf8)
        #expect(!edited.contains("mcp_servers"))
        #expect(edited.contains("[profiles.other]"))
        let backup = try #require(store.undoStack.last)
        let changed = Data((edited + "\n# user edit").utf8)
        try changed.write(to: config)
        #expect(throws: AccessAuditError.self) { try store.undoLastRevoke() }
        #expect(try Data(contentsOf: config) == changed)
        #expect(store.undoStack.count == 1)
        try FileManager.default.removeItem(at: backup.backupURL)
        #expect(throws: AccessAuditError.self) { try store.undoLastRevoke() }
        #expect(store.undoStack.count == 1)
    }
}

extension RouteAccessTests {
    @MainActor @Test func projectRevokePreservesOtherSettingsAndSharedSkills() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let a = root.appendingPathComponent(".codex")
        let b = root.appendingPathComponent(".codex_secondary")
        let shared = a.appendingPathComponent("skills/shared")
        try fm.createDirectory(at: shared, withIntermediateDirectories: true)
        try Data().write(to: shared.appendingPathComponent("SKILL.md"))
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: b.appendingPathComponent("skills"), withDestinationURL: a.appendingPathComponent("skills"))
        #expect(RouteAccess.compare(primary: a, secondary: b).contains(
            .init(name: "Skill · shared", primary: "configured", secondary: "configured")))
        let config = a.appendingPathComponent("config.toml")
        let original = """
        [projects."/fixture"]
        trust_level = "trusted"
        custom = true
        [projects."/fixture".settings]
        trust_level = "trusted"
        [projects."/other"]
        trust_level = "trusted"
        """
        try Data(original.utf8).write(to: config)
        let store = AccessAuditStore(homeDir: root, backupDirectory: root.appendingPathComponent("backups"))
        store.scanNow()
        let grant = try #require(store.grants.first { $0.title == "Trusted: /fixture" })
        try store.revoke(grant)
        var expected = original.components(separatedBy: "\n")
        expected.remove(at: 1)
        #expect(try String(contentsOf: config, encoding: .utf8) == expected.joined(separator: "\n"))
        try store.undoLastRevoke()
        #expect(try String(contentsOf: config, encoding: .utf8) == original)
    }
}
