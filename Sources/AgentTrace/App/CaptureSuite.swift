import AppKit

@MainActor
enum CaptureSuite {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--capture"), idx + 1 < args.count else {
            return false
        }
        let outputDir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
        Task { @MainActor in
            do {
                try await captureAll(to: outputDir)
                NSApplication.shared.terminate(nil)
                exit(0)
            } catch {
                fputs("Capture failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        return true
    }

    private static func captureAll(to dir: URL) async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let now = Date()
        let store = UsageStore.preview(
            states: [
                "codex": .stale(ProviderUsage(
                    fiveHour: UsageWindow(usedPercent: 21, resetsAt: now.addingTimeInterval(4 * 3600 + 6 * 60)),
                    weekly: UsageWindow(usedPercent: 53, resetsAt: now.addingTimeInterval(4 * 86400 + 18 * 3600)),
                    planLabel: "Plus",
                    resetCredits: UsageResetCredits(
                        availableCount: 2,
                        expirations: [now.addingTimeInterval(3 * 86400), now.addingTimeInterval(10 * 86400)])
                ), observedAt: now.addingTimeInterval(-12 * 60), message: "The request timed out."),
                "antigravity": .loaded(ProviderUsage(
                    fiveHour: UsageWindow(usedPercent: 8, resetsAt: now.addingTimeInterval(54 * 60)),
                    weekly: UsageWindow(usedPercent: 81, resetsAt: now.addingTimeInterval(2 * 86400 + 17 * 3600)),
                    modelWeekly: [.init(title: "Claude / GPT weekly", window: UsageWindow(usedPercent: 0, resetsAt: nil))],
                    windowLabelPrefix: "Gemini ",
                    modelFiveHour: [.init(title: "Claude / GPT 5-hour", window: UsageWindow(usedPercent: 0, resetsAt: nil))]
                )),
            ],
            lastUpdated: now
        )

        let sessionStore = SessionStore.preview(sessions: [
            AgentSession(
                id: "working-antigravity",
                providerID: "antigravity",
                model: "gemini-4-neon",
                projectID: "proj-code",
                projectName: "code",
                title: "Desktop Agent Session Monitoring",
                state: .working,
                startedAt: now.addingTimeInterval(-8 * 60),
                updatedAt: now.addingTimeInterval(-45),
                openURL: URL(string: "https://app.t3.codes/threads/example/working-antigravity"),
                isSubagent: false
            ),
            AgentSession(
                id: "waiting-codex",
                providerID: "codex",
                model: "gpt-5.2",
                projectID: "proj-agenttrace",
                projectName: "agenttrace",
                title: "Wire Session Awareness into AgentTrace",
                state: .waitingForInput,
                startedAt: now.addingTimeInterval(-22 * 60),
                updatedAt: now.addingTimeInterval(-3 * 60),
                openURL: URL(string: "https://app.t3.codes/threads/example/waiting-codex"),
                isSubagent: false
            ),
            AgentSession(
                id: "completed-codex",
                providerID: "codex",
                model: "gpt-5.2",
                projectID: "proj-code",
                projectName: "code",
                title: "Fix make install Across Repos",
                state: .completed,
                startedAt: now.addingTimeInterval(-2 * 3600),
                updatedAt: now.addingTimeInterval(-6 * 60),
                openURL: URL(string: "https://app.t3.codes/threads/example/completed-codex"),
                isSubagent: false
            ),
        ], lastUpdated: now)

        let prevHidden = AppSettings.shared.hiddenProviderIDs
        let prevMonitoring = AppSettings.shared.sessionMonitoringEnabled
        AppSettings.shared.hiddenProviderIDs = ["claude", "opencode", CodexAccountSelection.secondaryID]
        AppSettings.shared.sessionMonitoringEnabled = true
        defer {
            AppSettings.shared.hiddenProviderIDs = prevHidden
            AppSettings.shared.sessionMonitoringEnabled = prevMonitoring
        }

        // 1. Popover (Usage tab)
        let menuController = MenuViewController(store: store, sessionStore: sessionStore)
        try renderPNG(menuController.view, width: 320, fill: NSColor(white: 0.118, alpha: 1), to: dir.appendingPathComponent("popover.png"))

        let overflow = MenuViewController(store: store, sessionStore: sessionStore)
        overflow.maximumUsageHeight = 300
        overflow.usageScroll.scrollerStyle = .legacy
        overflow.view.frame.size = overflow.view.fittingSize
        overflow.usageScroll.autohidesScrollers = false
        overflow.view.layoutSubtreeIfNeeded()
        if let document = overflow.usageScroll.documentView {
            document.scrollToVisible(NSRect(x: 0, y: document.bounds.maxY - 1, width: 1, height: 1))
        }
        try renderPNG(overflow.view, width: 320, fill: NSColor(white: 0.118, alpha: 1),
                      to: dir.appendingPathComponent("popover-scrolled.png"))

        let accounts = [
            CodexProvider(homeDirectory: dir.appendingPathComponent("fixture-primary")),
            CodexProvider(id: "codex-secondary", displayName: "Codex 2", homeDirectory: dir.appendingPathComponent("fixture-secondary"))
        ]
        let primary = ProviderState.loaded(ProviderUsage(
            fiveHour: UsageWindow(usedPercent: 32, resetsAt: now.addingTimeInterval(16920)),
            weekly: UsageWindow(usedPercent: 5, resetsAt: now.addingTimeInterval(601200)), planLabel: "Plus"))
        let secondary = ProviderState.loaded(ProviderUsage(
            fiveHour: UsageWindow(usedPercent: 84, resetsAt: now.addingTimeInterval(4320)),
            weekly: UsageWindow(usedPercent: 47, resetsAt: now.addingTimeInterval(201600)), planLabel: "Pro"))
        let scheduled = ScheduledContinuation(
            providerID: accounts[0].id, target: .t3NewThread(projectID: "fixture", projectName: "Agent Trace"),
            sessionTitle: "New thread (Agent Trace)", prompt: "Check scheduled message layout",
            scheduledFor: now.addingTimeInterval(3600))
        let previewProject = T3ProjectRecord(id: "fixture", title: "Agent Trace", workspaceRoot: nil)
        for (name, item) in [("schedule-edit", scheduled), ("schedule-batch", nil), ("schedule-secondary", nil), ("schedule-recent", scheduled), ("schedule-shared", nil)] {
            let isSecondary = name == "schedule-secondary"
            var project = previewProject
            project.isSecondary = isSecondary
            let projects = name == "schedule-shared" ? [
                T3ProjectRecord(id: "primary", title: "Agent Trace", workspaceRoot: "/tmp/agent-trace-feature"),
                T3ProjectRecord(id: "secondary", title: "Agent Trace", workspaceRoot: "/tmp/agent-trace-feature", isSecondary: true)
            ] : [project]
            try await menuController.presentScheduleResumeDialog(
                for: accounts[isSecondary ? 1 : 0], resetAt: scheduled.scheduledFor, editing: item,
                preview: (projects, name == "schedule-recent" ? (1...12).map {
                    ("session-\($0)", "Review scheduled messages", "", accounts[0].id, accounts[0].displayName)
                } : [], { view in
                    try renderPNG(view, width: 320, fill: NSColor(white: 0.118, alpha: 1),
                                  to: dir.appendingPathComponent(name + ".png"))
                }))
        }
        for (name, state) in [("accounts", secondary), ("accounts-error", .failed("Sign in again.")), ("accounts-loading", .loading)] {
            let card = ProviderCardView(
                sections: [.init(provider: accounts[0], state: primary, email: "personal@example.com", pending: [scheduled]),
                           .init(provider: accounts[1], state: state, email: "long-work-account-name@example.com")],
                showResetCountdown: name == "accounts", accounts: accounts, onSelectAccount: { _ in },
                onScheduleResume: { _ in }, onCancelResume: { _ in })
            card.widthAnchor.constraint(equalToConstant: 288).isActive = true
            try renderPNG(card, width: 288, fill: NSColor(white: 0.118, alpha: 1), to: dir.appendingPathComponent(name + ".png"))
            if name == "accounts" {
                try renderPNG(card, width: 288, fill: .white, appearance: .aqua, to: dir.appendingPathComponent("accounts-light.png"))
            }
        }

        // 1b. Popover (Config tab)
        let previewConfigs = ConfigStore.preview(items: [
            ConfigItem(
                id: "claude-instructions",
                tool: .claude,
                category: .instructions,
                title: "CLAUDE.md",
                subtitle: "~/.claude/CLAUDE.md",
                fileURL: URL(fileURLWithPath: "/Users/example/.claude/CLAUDE.md"),
                previewLines: "# Global Claude Rules\nPrefer concise responses and run tests."
            ),
            ConfigItem(
                id: "codex-agents",
                tool: .codex,
                category: .instructions,
                title: "AGENTS.md",
                subtitle: "~/.codex/AGENTS.md",
                fileURL: URL(fileURLWithPath: "/Users/example/.codex/AGENTS.md"),
                previewLines: "## Goal\nMinimize tokens, maximize correctness."
            ),
            ConfigItem(
                id: "gemini-skill",
                tool: .gemini,
                category: .skills,
                title: "codebase-audit",
                subtitle: "~/.gemini/config/skills/codebase-audit/SKILL.md",
                fileURL: URL(fileURLWithPath: "/Users/example/.gemini/config/skills/codebase-audit/SKILL.md"),
                previewLines: "Run an extensive repository-wide engineering audit."
            ),
            ConfigItem(
                id: "claude-mcp",
                tool: .claude,
                category: .mcp,
                title: "github",
                subtitle: "npx -y @modelcontextprotocol/server-github",
                fileURL: URL(fileURLWithPath: "/Users/example/.claude/settings.json"),
                previewLines: "MCP server configured in ~/.claude/settings.json"
            ),
        ])
        let configController = MenuViewController(store: store, sessionStore: sessionStore, configStore: previewConfigs, initialTab: .config)
        try renderPNG(configController.view, width: 320, fill: NSColor(white: 0.118, alpha: 1), to: dir.appendingPathComponent("popover-config.png"))

        let skills = (1...14).map { index in
            ConfigItem(id: "skill-\(index)", tool: .codex, category: .skills, title: "Example skill \(index)",
                       subtitle: "~/.codex/skills/example-\(index)/SKILL.md",
                       fileURL: URL(fileURLWithPath: "/Users/example/.codex/skills/example-\(index)/SKILL.md"),
                       previewLines: "Example")
        }
        let longConfig = MenuViewController(store: store, sessionStore: sessionStore,
                                            configStore: .preview(items: skills), initialTab: .config)
        try renderPNG(longConfig.view, width: 320, fill: NSColor(white: 0.118, alpha: 1),
                      to: dir.appendingPathComponent("popover-config-long.png"))

        // 1c. Popover (Access tab)
        let previewAccess = AccessAuditStore.preview(grants: [
            AccessGrant(
                id: "claude-bash-wildcard",
                tool: .claude,
                kind: .permission,
                risk: .high,
                title: "Allow: Bash(*)",
                explanation: "Unrestricted shell command execution without prompting.",
                fileURL: URL(fileURLWithPath: "/Users/example/.claude/settings.json"),
                revokeAction: .removeJSONArrayEntry(
                    fileURL: URL(fileURLWithPath: "/Users/example/.claude/settings.json"),
                    keyPath: ["permissions", "allow"],
                    value: "Bash(*)"
                )
            ),
            AccessGrant(
                id: "claude-mcp-github",
                tool: .claude,
                kind: .mcpServer,
                risk: .high,
                title: "MCP: github",
                explanation: "MCP server has environment credentials (GITHUB_TOKEN).",
                fileURL: URL(fileURLWithPath: "/Users/example/.claude/settings.json"),
                revokeAction: .removeJSONObjectKey(
                    fileURL: URL(fileURLWithPath: "/Users/example/.claude/settings.json"),
                    keyPath: ["mcpServers"],
                    key: "github"
                )
            ),
            AccessGrant(
                id: "codex-mcp-local",
                tool: .codex,
                kind: .mcpServer,
                risk: .medium,
                title: "MCP: local",
                explanation: "Configured MCP server in ~/.codex/config.toml.",
                fileURL: URL(fileURLWithPath: "/Users/example/.codex/config.toml"),
                revokeAction: .removeTOMLSection(
                    fileURL: URL(fileURLWithPath: "/Users/example/.codex/config.toml"),
                    sectionHeader: "mcp_servers.local"
                )
            ),
        ], undoCount: 1)
        let accessController = MenuViewController(store: store, sessionStore: sessionStore, accessStore: previewAccess, initialTab: .access)
        try renderPNG(accessController.view, width: 320, fill: NSColor(white: 0.118, alpha: 1), to: dir.appendingPathComponent("popover-access.png"))

        // 2. Menu bar strip
        let tokens = [
            MenuBarLabel.Token(logoResource: "codex", text: "21%", locked: false),
            MenuBarLabel.Token(logoResource: "antigravity", text: "8%", locked: false),
        ]
        let labelImage = MenuBarLabel.image(tokens: tokens)
        let menuBarContainer = MenuBarStripPreviewView(image: labelImage)
        try renderPNG(menuBarContainer, width: nil, to: dir.appendingPathComponent("menubar.png"))

        // 3. Settings
        let settingsController = SettingsViewController()
        try renderPNG(settingsController.view, width: 360, fill: NSColor(white: 0.118, alpha: 1), to: dir.appendingPathComponent("settings.png"))

        print("Captured popover.png, menubar.png, settings.png to \(dir.path)")
    }

    private static func renderPNG(_ view: NSView, width: CGFloat?, fill: NSColor? = nil, appearance: NSAppearance.Name = .darkAqua, to url: URL) throws {
        view.appearance = NSAppearance(named: appearance)
        view.layoutSubtreeIfNeeded()
        let fitting = view.fittingSize
        let size = NSSize(width: width ?? fitting.width, height: fitting.height)
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(size.width * scale)),
            pixelsHigh: Int(ceil(size.height * scale)),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "CaptureSuite", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        rep.size = size

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        if let fill {
            fill.setFill()
            NSRect(origin: .zero, size: size).fill()
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "CaptureSuite", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try data.write(to: url)
    }
}

private final class MenuBarStripPreviewView: NSView {
    private let imageSize: NSSize

    init(image: NSImage) {
        self.imageSize = image.size
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let imageView = NSImageView(image: image)
        imageView.contentTintColor = .white
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var fittingSize: NSSize {
        NSSize(width: imageSize.width + 40, height: imageSize.height + 26)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.08, alpha: 1).setFill()
        bounds.fill()

        let pillRect = bounds.insetBy(dx: 8, dy: 8)
        NSColor(white: 0.14, alpha: 1).setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6).fill()
    }
}
