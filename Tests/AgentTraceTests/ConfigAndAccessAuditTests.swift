import Foundation
import Testing
@testable import AgentTrace

struct ConfigAndAccessAuditTests {
    @Test func testScanGlobalConfigsDiscoversExpectedItems() throws {
        let homeDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: homeDir) }

        try writeFile(
            at: homeDir.appendingPathComponent(".claude/CLAUDE.md"),
            contents: "# Claude Instructions\nAlways write tests."
        )
        try writeFile(
            at: homeDir.appendingPathComponent(".claude/settings.json"),
            contents: """
            {
              "mcpServers": {
                "filesystem": {
                  "command": "npx",
                  "args": ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"]
                }
              },
              "hooks": {
                "PreToolUse": [
                  { "command": "echo check" }
                ]
              }
            }
            """
        )
        try writeFile(
            at: homeDir.appendingPathComponent(".claude/skills/my-skill/SKILL.md"),
            contents: "# My Skill\nHelpful workflow."
        )
        try writeFile(
            at: homeDir.appendingPathComponent(".codex/AGENTS.md"),
            contents: "# Codex Agents\nKeep changes minimal."
        )
        try writeFile(
            at: homeDir.appendingPathComponent(".codex/config.toml"),
            contents: """
            approval_policy = "on-request"

            [mcp_servers.local]
            command = "local-mcp"
            """
        )
        try writeFile(
            at: homeDir.appendingPathComponent(".config/opencode/opencode.json"),
            contents: """
            {
              "mcp": {}
            }
            """
        )
        try writeFile(
            at: homeDir.appendingPathComponent(".gemini/GEMINI.md"),
            contents: "# Gemini Instructions\nBe concise."
        )

        let items = ConfigStore.scanGlobalConfigs(homeDir: homeDir)

        func expectItem(tool: AgentTool, category: ConfigCategory, title: String) {
            let match = items.first { $0.tool == tool && $0.category == category && $0.title == title }
            #expect(match != nil, "Expected \(tool.rawValue)/\(category.rawValue)/\(title)")
            #expect(match?.previewLines.isEmpty == false, "Expected non-empty previewLines for \(title)")
        }

        expectItem(tool: .claude, category: .instructions, title: "CLAUDE.md")
        expectItem(tool: .claude, category: .settings, title: "settings.json")
        expectItem(tool: .claude, category: .mcp, title: "filesystem")
        expectItem(tool: .claude, category: .hooks, title: "PreToolUse")
        expectItem(tool: .claude, category: .skills, title: "my-skill")
        expectItem(tool: .codex, category: .instructions, title: "AGENTS.md")
        expectItem(tool: .codex, category: .settings, title: "config.toml")
        expectItem(tool: .codex, category: .mcp, title: "local")
        expectItem(tool: .opencode, category: .settings, title: "opencode.json")
        expectItem(tool: .gemini, category: .instructions, title: "GEMINI.md")
    }

    @Test func testAuditGlobalAccessDetectsHighRiskGrants() throws {
        let homeDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: homeDir) }

        try writeFile(
            at: homeDir.appendingPathComponent(".claude/settings.json"),
            contents: """
            {
              "permissions": {
                "allow": ["Bash(*)"],
                "defaultMode": "bypassPermissions"
              },
              "mcpServers": {
                "github": {
                  "command": "npx",
                  "env": {
                    "GITHUB_TOKEN": "ghp_example"
                  }
                }
              }
            }
            """
        )
        try writeFile(
            at: homeDir.appendingPathComponent(".codex/config.toml"),
            contents: """
            approval_policy = "never"
            """
        )

        let grants = AccessAuditStore.auditGlobalAccess(homeDir: homeDir)

        func expectHighRiskGrant(tool: AgentTool, kind: AccessGrantKind, titleContains: String) {
            let match = grants.first {
                $0.tool == tool && $0.kind == kind && $0.title.contains(titleContains)
            }
            #expect(match != nil, "Expected \(tool.rawValue)/\(kind.rawValue) containing '\(titleContains)'")
            #expect(match?.risk == .high)
            #expect(match?.revokeAction != nil)
        }

        expectHighRiskGrant(tool: .claude, kind: .permission, titleContains: "Bash(*)")
        expectHighRiskGrant(tool: .claude, kind: .bypassMode, titleContains: "bypassPermissions")
        expectHighRiskGrant(tool: .claude, kind: .mcpServer, titleContains: "github")
        expectHighRiskGrant(tool: .codex, kind: .bypassMode, titleContains: "approval_policy")
    }

    @MainActor
    @Test func testRevokeAndUndoRestoresSettingsFile() throws {
        let homeDir = try makeTempDirectory()
        let backupDir = try makeTempDirectory()
        defer {
            try? FileManager.default.removeItem(at: homeDir)
            try? FileManager.default.removeItem(at: backupDir)
        }

        let settingsURL = homeDir.appendingPathComponent(".claude/settings.json")
        let originalContent = """
        {
          "permissions": {
            "allow": ["Bash(*)", "Read"]
          }
        }
        """
        try writeFile(at: settingsURL, contents: originalContent)

        let store = AccessAuditStore(homeDir: homeDir, backupDirectory: backupDir)
        store.scanNow()

        let bashGrant = try #require(store.grants.first {
            $0.tool == .claude && $0.kind == .permission && $0.title == "Allow: Bash(*)"
        })

        try store.revoke(bashGrant)

        let updatedData = try Data(contentsOf: settingsURL)
        let updatedJSON = try #require(
            try JSONSerialization.jsonObject(with: updatedData) as? [String: Any]
        )
        let updatedPermissions = try #require(updatedJSON["permissions"] as? [String: Any])
        let updatedAllow = try #require(updatedPermissions["allow"] as? [String])
        #expect(!updatedAllow.contains("Bash(*)"))
        #expect(updatedAllow.contains("Read"))
        #expect(store.undoStack.count == 1)

        try store.undoLastRevoke()

        let restoredContent = try String(contentsOf: settingsURL, encoding: .utf8)
        #expect(restoredContent == originalContent)
        #expect(store.undoStack.isEmpty)
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeFile(at url: URL, contents: String) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: url)
    }
}
