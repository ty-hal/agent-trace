import Foundation

enum AgentTool: String, CaseIterable, Sendable, Hashable {
    case claude = "claude"
    case codex = "codex"
    case opencode = "opencode"
    case gemini = "antigravity"

    var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .gemini: "Gemini"
        }
    }

    var logoResource: String { rawValue }
}

enum ConfigCategory: String, CaseIterable, Sendable, Hashable {
    case instructions
    case skills
    case agents
    case hooks
    case mcp
    case settings

    var displayName: String {
        switch self {
        case .instructions: "Instructions"
        case .skills: "Skills"
        case .agents: "Agents"
        case .hooks: "Hooks"
        case .mcp: "MCP"
        case .settings: "Settings"
        }
    }

    var symbolName: String {
        switch self {
        case .instructions: "doc.text"
        case .skills: "sparkles"
        case .agents: "person.2"
        case .hooks: "bolt"
        case .mcp: "server.rack"
        case .settings: "gearshape"
        }
    }
}

struct ConfigItem: Identifiable, Sendable, Hashable {
    let id: String
    let tool: AgentTool
    let category: ConfigCategory
    let title: String
    let subtitle: String?
    let fileURL: URL
    let previewLines: String
}
