import Foundation

enum AgentSessionState: String, Equatable, Sendable {
    case working
    case waitingForInput
    case completed
    case failed
    case interrupted
    case unknown
}

struct SessionContextUsage: Equatable, Sendable {
    enum Provenance: String, Equatable, Sendable {
        case measured
    }

    let usedTokens: Int
    let maxTokens: Int?
    let provenance: Provenance

    init?(usedTokens: Int?, maxTokens: Int?, provenance: Provenance = .measured) {
        guard let usedTokens, usedTokens > 0 else { return nil }
        self.usedTokens = usedTokens
        self.maxTokens = (maxTokens ?? 0) > 0 ? maxTokens : nil
        self.provenance = provenance
    }

    var compactLabel: String {
        let used = Self.formatTokens(usedTokens)
        if let maxTokens {
            return "\(used) / \(Self.formatTokens(maxTokens))"
        }
        return used
    }

    static func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            let millions = Double(count) / 1_000_000.0
            let rounded = (millions * 10).rounded() / 10
            if rounded.truncatingRemainder(dividingBy: 1) == 0 {
                return "\(Int(rounded))M"
            }
            return String(format: "%.1fM", rounded)
        }
        if count >= 1_000 {
            let thousands = Int((Double(count) / 1_000.0).rounded())
            return "\(thousands)k"
        }
        return "\(count)"
    }
}

struct SessionRunMetrics: Equatable, Sendable {
    let toolCalls: Int
    let commandCalls: Int
    let codegraphCalls: Int
    let rtkCalls: Int
    let readCalls: Int
    let editCalls: Int
    let subagentCalls: Int
    let compactions: Int
}

struct AgentSession: Identifiable, Equatable, Sendable {
    let id: String
    let providerID: String
    let model: String?
    var thinkingMode: String? = nil
    let projectID: String
    let projectName: String
    var projectPath: String? = nil
    let title: String
    let state: AgentSessionState
    let startedAt: Date?
    let updatedAt: Date?
    let openURL: URL?
    let isSubagent: Bool
    var latestRunID: String? = nil
    var contextUsage: SessionContextUsage? = nil
    var environmentID: String? = nil
    var databasePath: String? = nil
    var isStale = false

    var sessionKey: String { (environmentID ?? databasePath ?? "local") + "/" + id }
    var runKey: String { sessionKey + "/" + (latestRunID ?? "unknown") }
}

enum AgentSessionMapping {
    /// Maps a T3 thread `status` + `waitingForInput` flag to AgentTrace's session state.
    static func state(status: String?, waitingForInput: Bool) -> AgentSessionState {
        if waitingForInput { return .waitingForInput }
        switch (status ?? "").lowercased() {
        case "queued", "preparing", "starting", "running", "waiting":
            return .working
        case "completed":
            return .completed
        case "error", "failed":
            return .failed
        case "interrupted", "canceled", "cancelled":
            return .interrupted
        default:
            return .unknown
        }
    }

    /// Normalizes T3 `providerInstanceId` values onto AgentTrace provider IDs when possible.
    static func normalizeProviderID(_ raw: String?) -> String {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "codex", "openai", "chatgpt":
            return "codex"
        case "antigravity", "gemini":
            return "antigravity"
        case "claude", "anthropic":
            return "claude"
        case "opencode":
            return "opencode"
        case "":
            return "unknown"
        default:
            return value
        }
    }
}

/// Defensive DTO for one element of `t3 thread list --json`.
struct T3ThreadDTO: Decodable, Sendable {
    var threadId: String?
    var projectId: String?
    var title: String?
    var link: String?
    var status: String?
    var providerInstanceId: String?
    var model: String?
    var waitingForInput: Bool?
    var parentThreadId: String?
    var latestRunId: String?
    var createdAt: String?
    var updatedAt: String?

    func toSession(projectName: String, dateParser: ISO8601DateFormatter) -> AgentSession? {
        guard let threadId, !threadId.isEmpty else { return nil }
        let projectID = projectId ?? ""
        let name = projectName.isEmpty
            ? (projectID.isEmpty ? "Project" : String(projectID.prefix(8)))
            : projectName
        return AgentSession(
            id: threadId,
            providerID: AgentSessionMapping.normalizeProviderID(providerInstanceId),
            model: model?.nonBlank,
            projectID: projectID,
            projectName: name,
            title: title?.nonBlank ?? "Untitled session",
            state: AgentSessionMapping.state(status: status, waitingForInput: waitingForInput ?? false),
            startedAt: Self.parseDate(createdAt, with: dateParser),
            updatedAt: Self.parseDate(updatedAt, with: dateParser),
            openURL: link.flatMap(URL.init(string:)),
            isSubagent: parentThreadId != nil,
            latestRunID: latestRunId?.nonBlank
        )
    }

    private static func parseDate(_ raw: String?, with formatter: ISO8601DateFormatter) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return formatter.date(from: raw) ?? ISO8601Timestamp.date(from: raw)
    }
}
