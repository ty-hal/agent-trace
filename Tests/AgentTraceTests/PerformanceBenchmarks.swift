import AppKit
import Foundation
import Testing
@testable import AgentTrace

@Suite("PerformanceBenchmarks")
struct PerformanceBenchmarks {
    private struct BenchmarkResult {
        let name: String
        let iterations: Int
        let meanMs: Double
        let p50Ms: Double
        let p95Ms: Double

        var formatted: String {
            String(
                format: "BENCH %-36s | n=%2d | mean=%7.3f ms | p50=%7.3f ms | p95=%7.3f ms",
                (name as NSString).utf8String!,
                iterations,
                meanMs,
                p50Ms,
                p95Ms
            )
        }
    }

    private func measure(
        _ name: String,
        warmup: Int = 3,
        iterations: Int = 25,
        _ block: () -> Void
    ) -> BenchmarkResult {
        for _ in 0..<warmup { block() }
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let start = CFAbsoluteTimeGetCurrent()
            block()
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            samples.append(elapsedMs)
        }
        samples.sort()
        let mean = samples.reduce(0, +) / Double(samples.count)
        let p50 = samples[samples.count / 2]
        let p95 = samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))]
        return BenchmarkResult(name: name, iterations: iterations, meanMs: mean, p50Ms: p50, p95Ms: p95)
    }

    /// Creates a realistic-to-heavy global config fixture (~500 KB .claude.json, 40 skills, 10 agents, 15 MCPs).
    private func makeRealisticHomeFixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-trace-bench-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default

        let claudeDir = root.appendingPathComponent(".claude", isDirectory: true)
        let claudeSkills = claudeDir.appendingPathComponent("skills", isDirectory: true)
        let claudeAgents = claudeDir.appendingPathComponent("agents", isDirectory: true)
        let codexDir = root.appendingPathComponent(".codex", isDirectory: true)
        let codexSkills = codexDir.appendingPathComponent("skills", isDirectory: true)
        let openCodeDir = root.appendingPathComponent(".config/opencode", isDirectory: true)
        let geminiSkills = root.appendingPathComponent(".gemini/config/skills", isDirectory: true)

        for dir in [claudeSkills, claudeAgents, codexSkills, openCodeDir, geminiSkills] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Large instruction files (~32 KB each)
        let longMarkdown = "# Global Instructions\n\n" + String(repeating: "- Follow strict conventions and verify all changes.\n", count: 600)
        try longMarkdown.write(to: claudeDir.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        try longMarkdown.write(to: codexDir.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try longMarkdown.write(to: root.appendingPathComponent(".gemini/GEMINI.md"), atomically: true, encoding: .utf8)

        // 40 skills across Claude, Codex, Gemini (~16 KB each)
        let skillBody = "---\nname: sample-skill\ndescription: Sample skill\n---\n\n" + String(repeating: "Detailed instruction step.\n", count: 500)
        for i in 0..<20 {
            let dir = geminiSkills.appendingPathComponent(String(format: "skill-%02d", i), isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try skillBody.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        for i in 0..<10 {
            let dir = claudeSkills.appendingPathComponent(String(format: "cskill-%02d", i), isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try skillBody.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        for i in 0..<10 {
            let dir = codexSkills.appendingPathComponent(String(format: "xskill-%02d", i), isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try skillBody.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }

        // 10 custom agents
        for i in 0..<10 {
            try skillBody.write(to: claudeAgents.appendingPathComponent(String(format: "agent-%02d.md", i)), atomically: true, encoding: .utf8)
        }

        // Claude settings.json with permissions, hooks, and 10 MCP servers
        var mcpServers: [String: Any] = [:]
        for i in 0..<10 {
            mcpServers["server-\(i)"] = [
                "command": "npx",
                "args": ["-y", "@example/mcp-server-\(i)"],
                "env": i % 3 == 0 ? ["API_TOKEN": "secret-\(i)"] : [:],
            ]
        }
        let claudeSettings: [String: Any] = [
            "permissions": [
                "allow": ["Bash(*)", "Read", "Write", "Bash(git status)", "Bash(npm test)"],
                "defaultMode": "bypassPermissions",
            ],
            "hooks": [
                "PreToolUse": [["command": "echo pre"]],
                "PostToolUse": [["command": "echo post"]],
            ],
            "mcpServers": mcpServers,
        ]
        let settingsData = try JSONSerialization.data(withJSONObject: claudeSettings, options: [.prettyPrinted])
        try settingsData.write(to: claudeDir.appendingPathComponent("settings.json"))

        // Large ~/.claude.json (~500 KB simulating real Claude Code project history)
        var projects: [String: Any] = [:]
        let dummyHistory = Array(repeating: "previous prompt text with context and details", count: 30)
        for i in 0..<150 {
            projects["/Users/bench/code/project-\(i)"] = [
                "hasTrustDialogAccepted": i % 5 == 0,
                "history": dummyHistory,
            ]
        }
        let claudeJSON: [String: Any] = [
            "projects": projects,
            "mcpServers": ["global-github": ["command": "npx", "args": ["-y", "mcp-github"], "env": ["GITHUB_TOKEN": "ghp_xxx"]]],
        ]
        let claudeJSONData = try JSONSerialization.data(withJSONObject: claudeJSON)
        try claudeJSONData.write(to: root.appendingPathComponent(".claude.json"))

        // Codex config.toml
        var toml = "approval_policy = \"never\"\nsandbox_mode = \"workspace-write\"\n\n"
        for i in 0..<5 {
            toml += "[mcp_servers.codex-\(i)]\ncommand = \"npx\"\nargs = [\"-y\", \"server-\(i)\"]\n\n"
        }
        try toml.write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)

        // OpenCode opencode.json
        let openCode: [String: Any] = [
            "mcp": [
                "local-db": ["command": "node", "args": ["db.js"], "env": ["DB_SECRET": "abc"]],
            ],
            "permission": ["bash": "allow"],
        ]
        try JSONSerialization.data(withJSONObject: openCode, options: [.prettyPrinted])
            .write(to: openCodeDir.appendingPathComponent("opencode.json"))

        return root
    }

    @Test("Baseline benchmarks for ConfigStore, AccessAuditStore, and MenuViewController")
    func runBenchmarks() throws {
        let home = try makeRealisticHomeFixture()
        defer { try? FileManager.default.removeItem(at: home) }

        let configBench = measure("ConfigStore.scanGlobalConfigs", warmup: 2, iterations: 20) {
            let items = ConfigStore.scanGlobalConfigs(homeDir: home)
            #expect(items.count >= 50)
        }

        let accessBench = measure("AccessAuditStore.auditGlobalAccess", warmup: 2, iterations: 20) {
            let grants = AccessAuditStore.auditGlobalAccess(homeDir: home)
            #expect(grants.count >= 15)
        }

        print(configBench.formatted)
        print(accessBench.formatted)
    }

    @MainActor
    @Test("Baseline UI benchmark for MenuViewController tab reloads")
    func runUIBenchmarks() throws {
        let home = try makeRealisticHomeFixture()
        defer { try? FileManager.default.removeItem(at: home) }

        let items = ConfigStore.scanGlobalConfigs(homeDir: home)
        let grants = AccessAuditStore.auditGlobalAccess(homeDir: home)

        let usageStore = UsageStore.preview(states: [:], lastUpdated: Date())
        let sessionStore = SessionStore.preview(sessions: [])
        let configStore = ConfigStore.preview(items: items)
        let accessStore = AccessAuditStore.preview(grants: grants)

        let configController = MenuViewController(
            store: usageStore,
            sessionStore: sessionStore,
            configStore: configStore,
            accessStore: accessStore,
            initialTab: .config
        )
        _ = configController.view

        let configReloadBench = measure("MenuVC.reloadContent (Config tab)", warmup: 2, iterations: 15) {
            configController.reloadContent()
        }

        let accessController = MenuViewController(
            store: usageStore,
            sessionStore: sessionStore,
            configStore: configStore,
            accessStore: accessStore,
            initialTab: .access
        )
        _ = accessController.view

        let accessReloadBench = measure("MenuVC.reloadContent (Access tab)", warmup: 2, iterations: 15) {
            accessController.reloadContent()
        }

        // Simulate background UsageStore notification while user is on Config tab
        let crossTabBench = measure("Cross-tab UsageStore notify on Config", warmup: 2, iterations: 15) {
            NotificationCenter.default.post(name: UsageStore.didChangeNotification, object: usageStore)
        }

        // First-render (cold view creation + layout) on large lists
        let configFirstRenderBench = measure("ConfigTabView first-render (large)", warmup: 1, iterations: 5) {
            let view = ConfigTabView(store: configStore)
            view.frame = NSRect(x: 0, y: 0, width: 288, height: 420)
            view.layoutSubtreeIfNeeded()
        }

        let accessFirstRenderBench = measure("AccessTabView first-render (large)", warmup: 1, iterations: 5) {
            let view = AccessTabView(store: accessStore)
            view.frame = NSRect(x: 0, y: 0, width: 288, height: 420)
            view.layoutSubtreeIfNeeded()
        }

        print(configReloadBench.formatted)
        print(accessReloadBench.formatted)
        print(crossTabBench.formatted)
        print(configFirstRenderBench.formatted)
        print(accessFirstRenderBench.formatted)
    }

    @Test("Multi-account Codex and Scheduled Continuation benchmarks")
    @MainActor
    func codexAndContinuationBenchmarks() throws {
        // 1. Realistic sessions fixture (20 sessions across Codex primary & secondary)
        let now = Date()
        var sessions: [AgentSession] = []
        sessions.reserveCapacity(20)
        for i in 0..<20 {
            let providerID = (i % 3 == 0) ? "codex-secondary" : "codex"
            let started = now.addingTimeInterval(Double(-i * 600))
            let updated = now.addingTimeInterval(Double(-i * 60))
            sessions.append(AgentSession(
                id: "thread-\(i)",
                providerID: providerID,
                model: "gpt-6.3-astra",
                projectID: "proj-\(i % 4)",
                projectName: "project-\(i % 4)",
                title: "Session \(i) work item",
                state: .completed,
                startedAt: started,
                updatedAt: updated,
                openURL: nil,
                isSubagent: false
            ))
        }

        let codexResolveBench = measure("CodexAccountSelection.resolve (20s)", warmup: 3, iterations: 50) {
            _ = CodexAccountSelection.resolve(
                available: [CodexAccountSelection.primaryID, CodexAccountSelection.secondaryID],
                override: nil,
                sessions: sessions
            )
        }

        // 2. Realistic 1,000-line session_index.jsonl (~128 KB)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-trace-codex-index-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let indexURL = tmpDir.appendingPathComponent("session_index.jsonl")
        var lines: [String] = []
        lines.reserveCapacity(1000)
        for i in 0..<1000 {
            let uuid = String(format: "01a2a80c-2865-7e53-afc6-%012d", i % 750)
            lines.append("{\"id\":\"\(uuid)\",\"thread_name\":\"Task \(i) investigate performance and login flow\",\"updated_at\":\"2026-12-24T12:34:58.812098Z\"}")
        }
        try lines.joined(separator: "\n").write(to: indexURL, atomically: true, encoding: .utf8)

        let codexIndexColdBench = measure("Codex index cold parse (1k lines)", warmup: 2, iterations: 20) {
            _ = MenuViewController.loadRecentCodexSessions(from: indexURL.path, limit: nil, bypassCache: true)
        }
        let codexIndexWarmBench = measure("Codex index warm cache (1k lines)", warmup: 2, iterations: 50) {
            _ = MenuViewController.loadRecentCodexSessions(from: indexURL.path, limit: nil, bypassCache: false)
        }

        print(codexResolveBench.formatted)
        print(codexIndexColdBench.formatted)
        print(codexIndexWarmBench.formatted)
    }
}
