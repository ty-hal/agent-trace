import Foundation

enum AccessRiskLevel: Int, Comparable, Sendable, CaseIterable {
    case low = 0
    case medium = 1
    case high = 2

    var label: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    static func < (lhs: AccessRiskLevel, rhs: AccessRiskLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum AccessGrantKind: String, Sendable, Hashable {
    case permission
    case mcpServer
    case trustedFolder
    case hook
    case bypassMode

    var displayName: String {
        switch self {
        case .permission: return "Permission"
        case .mcpServer: return "MCP Server"
        case .trustedFolder: return "Trusted Folder"
        case .hook: return "Hook"
        case .bypassMode: return "Bypass Mode"
        }
    }
}

enum RevokeAction: Sendable, Hashable {
    case removeJSONArrayEntry(fileURL: URL, keyPath: [String], value: String)
    case removeJSONObjectKey(fileURL: URL, keyPath: [String], key: String)
    case removeTOMLSection(fileURL: URL, sectionHeader: String)
    case removeTOMLLine(fileURL: URL, key: String)
}

struct AccessGrant: Identifiable, Sendable, Hashable {
    let id: String
    let tool: AgentTool
    let kind: AccessGrantKind
    let risk: AccessRiskLevel
    let title: String
    let explanation: String
    let fileURL: URL
    let revokeAction: RevokeAction?
}

struct RevokeBackup: Identifiable, Sendable {
    let id: UUID
    let grantTitle: String
    let fileURL: URL
    let backupURL: URL
    let timestamp: Date
    var postEditDigest: Data? = nil
}
