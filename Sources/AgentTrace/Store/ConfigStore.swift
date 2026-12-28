import Foundation

@MainActor
final class ConfigStore {
    static let shared = ConfigStore()
    static let didChangeNotification = Notification.Name("ConfigStoreDidChange")

    private(set) var items: [ConfigItem] = []
    private(set) var lastScanned: Date?
    private var scanTask: Task<Void, Never>?

    private init() {}

    func scan() {
        scanTask?.cancel()
        scanTask = Task { [weak self] in
            let scanned = await Task.detached(priority: .utility) {
                Self.scanGlobalConfigs()
            }.value
            guard !Task.isCancelled, let self else { return }
            let changed = self.items != scanned || self.lastScanned == nil
            self.items = scanned
            self.lastScanned = Date()
            if changed {
                NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
            }
        }
    }

    static func preview(items: [ConfigItem]) -> ConfigStore {
        let store = ConfigStore()
        store.items = items
        store.lastScanned = Date()
        return store
    }

    nonisolated static func scanGlobalConfigs(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [ConfigItem] {
        var results: [ConfigItem] = []
        let fm = FileManager.default
        var jsonCache: [URL: [String: Any]] = [:]

        func cachedJSONObject(from url: URL) -> [String: Any]? {
            if let cached = jsonCache[url] { return cached }
            guard let parsed = Self.readJSONObject(from: url) else { return nil }
            jsonCache[url] = parsed
            return parsed
        }

        func addFile(
            tool: AgentTool,
            category: ConfigCategory,
            title: String,
            subtitle: String? = nil,
            url: URL
        ) {
            guard fm.fileExists(atPath: url.path) else { return }
            let preview = Self.readPreviewLines(from: url)
            results.append(
                ConfigItem(
                    id: "\(tool.rawValue):\(category.rawValue):\(url.path)",
                    tool: tool,
                    category: category,
                    title: title,
                    subtitle: subtitle,
                    fileURL: url,
                    previewLines: preview
                )
            )
        }

        func addSkills(tool: AgentTool, directory: URL) {
            guard let children = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let skillFile = child.appendingPathComponent("SKILL.md")
                guard fm.fileExists(atPath: skillFile.path) else { continue }
                addFile(
                    tool: tool,
                    category: .skills,
                    title: child.lastPathComponent,
                    subtitle: skillFile.lastPathComponent,
                    url: skillFile
                )
            }
        }

        func addMarkdownFiles(tool: AgentTool, category: ConfigCategory, directory: URL) {
            guard let children = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { return }
            for child in children
                .filter({ $0.pathExtension.lowercased() == "md" })
                .sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            {
                addFile(
                    tool: tool,
                    category: category,
                    title: child.deletingPathExtension().lastPathComponent,
                    subtitle: child.lastPathComponent,
                    url: child
                )
            }
        }

        func addMCPServers(tool: AgentTool, url: URL, key: String = "mcpServers") {
            guard let dict = cachedJSONObject(from: url),
                  let servers = dict[key] as? [String: Any]
            else { return }
            for name in servers.keys.sorted() {
                let config = servers[name] as? [String: Any]
                let command = config?["command"] as? String
                let args = (config?["args"] as? [String])?.joined(separator: " ")
                let serverURL = config?["url"] as? String
                let subtitle: String?
                if let serverURL, !serverURL.isEmpty {
                    subtitle = serverURL
                } else if let command, !command.isEmpty {
                    subtitle = [command, args].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                } else {
                    subtitle = nil
                }
                let preview = Self.truncate(subtitle ?? name)
                results.append(
                    ConfigItem(
                        id: "\(tool.rawValue):mcp:\(url.path):\(name)",
                        tool: tool,
                        category: .mcp,
                        title: name,
                        subtitle: subtitle,
                        fileURL: url,
                        previewLines: preview
                    )
                )
            }
        }

        // MARK: Claude Code
        let claudeDir = homeDir.appendingPathComponent(".claude")
        let claudeSettings = claudeDir.appendingPathComponent("settings.json")
        let claudeJSON = homeDir.appendingPathComponent(".claude.json")
        addFile(tool: .claude, category: .instructions, title: "CLAUDE.md", url: claudeDir.appendingPathComponent("CLAUDE.md"))
        addFile(tool: .claude, category: .settings, title: "settings.json", url: claudeSettings)
        addFile(tool: .claude, category: .settings, title: "settings.local.json", url: claudeDir.appendingPathComponent("settings.local.json"))
        addSkills(tool: .claude, directory: claudeDir.appendingPathComponent("skills"))
        addMarkdownFiles(tool: .claude, category: .agents, directory: claudeDir.appendingPathComponent("agents"))
        addMCPServers(tool: .claude, url: claudeJSON)
        addMCPServers(tool: .claude, url: claudeSettings)
        if let dict = cachedJSONObject(from: claudeSettings),
           let hooks = dict["hooks"] as? [String: Any]
        {
            for event in hooks.keys.sorted() {
                let count = (hooks[event] as? [Any])?.count
                let subtitle = count.map { "\($0) hook\($0 == 1 ? "" : "s")" }
                results.append(
                    ConfigItem(
                        id: "claude:hooks:\(claudeSettings.path):\(event)",
                        tool: .claude,
                        category: .hooks,
                        title: event,
                        subtitle: subtitle,
                        fileURL: claudeSettings,
                        previewLines: Self.truncate(subtitle ?? event)
                    )
                )
            }
        }

        // MARK: Codex
        for directory in [".codex", ".codex_secondary"] {
            let codexDir = homeDir.appendingPathComponent(directory)
            let codexConfig = codexDir.appendingPathComponent("config.toml")
            addFile(tool: .codex, category: .instructions, title: "AGENTS.md", url: codexDir.appendingPathComponent("AGENTS.md"))
            addFile(tool: .codex, category: .instructions, title: "instructions.md", url: codexDir.appendingPathComponent("instructions.md"))
            addFile(tool: .codex, category: .settings, title: "config.toml", url: codexConfig)
            addSkills(tool: .codex, directory: codexDir.appendingPathComponent("skills"))
            if let toml = try? String(contentsOf: codexConfig, encoding: .utf8) {
                for name in Self.parseCodexMCPServerNames(from: toml) {
                    results.append(
                        ConfigItem(
                            id: "codex:mcp:\(codexConfig.path):\(name)",
                            tool: .codex,
                            category: .mcp,
                            title: name,
                            subtitle: "config.toml",
                            fileURL: codexConfig,
                            previewLines: "[mcp_servers.\(name)]"
                        )
                    )
                }
            }

        }

        // MARK: OpenCode
        let openCodeDir = homeDir.appendingPathComponent(".config/opencode")
        let openCodeJSON = openCodeDir.appendingPathComponent("opencode.json")
        addFile(tool: .opencode, category: .instructions, title: "AGENTS.md", url: openCodeDir.appendingPathComponent("AGENTS.md"))
        addFile(tool: .opencode, category: .settings, title: "opencode.json", url: openCodeJSON)
        addSkills(tool: .opencode, directory: openCodeDir.appendingPathComponent("skills"))
        addMarkdownFiles(tool: .opencode, category: .agents, directory: openCodeDir.appendingPathComponent("agents"))
        addMCPServers(tool: .opencode, url: openCodeJSON, key: "mcp")

        // MARK: Gemini / Antigravity
        let geminiDir = homeDir.appendingPathComponent(".gemini")
        let geminiSettings = geminiDir.appendingPathComponent("settings.json")
        let antigravityMCP = geminiDir.appendingPathComponent("antigravity/mcp_config.json")
        addFile(tool: .gemini, category: .instructions, title: "GEMINI.md", url: geminiDir.appendingPathComponent("GEMINI.md"))
        addFile(tool: .gemini, category: .settings, title: "settings.json", url: geminiSettings)
        addSkills(tool: .gemini, directory: geminiDir.appendingPathComponent("config/skills"))
        addSkills(tool: .gemini, directory: geminiDir.appendingPathComponent("skills"))
        addMCPServers(tool: .gemini, url: geminiSettings)
        addMCPServers(tool: .gemini, url: antigravityMCP)

        return results
    }

    nonisolated private static func readJSONObject(from url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object
    }

    nonisolated private static func parseCodexMCPServerNames(from toml: String) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        for rawLine in toml.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("[mcp_servers."), line.hasSuffix("]") else { continue }
            let inner = line.dropFirst("[mcp_servers.".count).dropLast()
            let name = inner.split(separator: ".", maxSplits: 1).first.map(String.init)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if let name, !name.isEmpty, seen.insert(name).inserted {
                names.append(name)
            }
        }
        return names.sorted()
    }

    nonisolated private static func readPreviewLines(from url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096), !data.isEmpty else { return "" }
        let text = String(decoding: data, as: UTF8.self)
        var collected: [String] = []
        collected.reserveCapacity(4)
        text.enumerateLines { line, stop in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                collected.append(trimmed)
                if collected.count == 4 {
                    stop = true
                }
            }
        }
        return truncate(collected.joined(separator: "\n"))
    }

    nonisolated private static func truncate(_ text: String, maxLength: Int = 240) -> String {
        guard text.count > maxLength else { return text }
        let endIndex = text.index(text.startIndex, offsetBy: maxLength - 1)
        return String(text[..<endIndex]) + "…"
    }
}
