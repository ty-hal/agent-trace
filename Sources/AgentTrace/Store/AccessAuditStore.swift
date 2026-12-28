import CryptoKit
import Foundation

enum AccessAuditError: LocalizedError {
    case changedSinceRevoke
    case notRevocable
    case invalidJSONStructure(String)
    case invalidTOMLStructure(String)
    case backupMissing(URL)

    var errorDescription: String? {
        switch self {
        case .changedSinceRevoke:
            return "The file changed after revocation. Undo would overwrite newer edits."
        case .notRevocable:
            return "This access grant cannot be automatically revoked."
        case .invalidJSONStructure(let detail):
            return "Could not update JSON configuration: \(detail)"
        case .invalidTOMLStructure(let detail):
            return "Could not update TOML configuration: \(detail)"
        case .backupMissing(let url):
            return "Backup file is missing at \(url.path)."
        }
    }
}

@MainActor
final class AccessAuditStore {
    static let shared = AccessAuditStore()
    static let didChangeNotification = Notification.Name("AccessAuditStoreDidChange")

    private(set) var grants: [AccessGrant] = []
    private(set) var undoStack: [RevokeBackup] = []
    private(set) var lastScanned: Date?
    private(set) var recentChangeAlert: String?

    private let homeDir: URL
    private let backupDirectory: URL
    private var watcher: ConfigFileWatcher?
    private var isScanning = false

    init(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        backupDirectory: URL? = nil
    ) {
        self.homeDir = homeDir
        if let backupDirectory {
            self.backupDirectory = backupDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? homeDir.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.backupDirectory = appSupport
                .appendingPathComponent("AgentTrace", isDirectory: true)
                .appendingPathComponent("backups", isDirectory: true)
        }
    }

    static func preview(grants: [AccessGrant], undoCount: Int = 0) -> AccessAuditStore {
        let store = AccessAuditStore()
        store.grants = sortGrants(grants)
        store.lastScanned = Date()
        let dummyURL = URL(fileURLWithPath: "/dev/null")
        store.undoStack = (0..<max(0, undoCount)).map { idx in
            RevokeBackup(
                id: UUID(),
                grantTitle: "Preview Backup \(idx + 1)",
                fileURL: dummyURL,
                backupURL: dummyURL,
                timestamp: Date()
            )
        }
        return store
    }

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        let targetHome = homeDir
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                Self.auditGlobalAccess(homeDir: targetHome)
            }.value
            guard let self else { return }
            self.isScanning = false
            self.applyScanResults(found, alertOnNewHighRisk: false)
        }
    }

    func scanNow() {
        let found = Self.auditGlobalAccess(homeDir: homeDir)
        applyScanResults(found, alertOnNewHighRisk: false)
    }

    func startWatching(onExternalChange: (@MainActor () -> Void)? = nil) {
        stopWatching()
        let watcher = ConfigFileWatcher(homeDir: homeDir)
        self.watcher = watcher
        let targetHome = homeDir
        watcher.start { [weak self] in
            Task { @MainActor [weak self] in
                let found = await Task.detached(priority: .utility) {
                    Self.auditGlobalAccess(homeDir: targetHome)
                }.value
                guard let self else { return }
                self.applyScanResults(found, alertOnNewHighRisk: true)
                onExternalChange?()
            }
        }
    }

    func stopWatching() {
        watcher?.stop()
        watcher = nil
    }

    func clearAlert() {
        guard recentChangeAlert != nil else { return }
        recentChangeAlert = nil
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    func revoke(_ grant: AccessGrant) throws {
        guard let action = grant.revokeAction else {
            throw AccessAuditError.notRevocable
        }

        let fm = FileManager.default
        guard (try grant.fileURL.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw AccessAuditError.notRevocable
        }
        try fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupDirectory.path)

        let timestamp = Self.backupTimestampString(from: Date())
        let safeName = grant.fileURL.lastPathComponent.replacingOccurrences(of: "/", with: "_")
        let backupURL = backupDirectory.appendingPathComponent("\(timestamp)-\(UUID().uuidString.prefix(8))-\(safeName)")
        try fm.copyItem(at: grant.fileURL, to: backupURL)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)

        switch action {
        case let .removeJSONArrayEntry(fileURL, keyPath, value):
            try Self.mutateJSON(at: fileURL) { root in
                try Self.removeEntry(value, at: keyPath, in: &root)
            }
        case let .removeJSONObjectKey(fileURL, keyPath, key):
            try Self.mutateJSON(at: fileURL) { root in
                try Self.removeKey(key, at: keyPath, in: &root)
            }
        case let .removeTOMLSection(fileURL, sectionHeader):
            try Self.removeTOMLSection(at: fileURL, sectionHeader: sectionHeader)
        case let .removeTOMLLine(fileURL, key):
            try Self.removeTOMLLine(at: fileURL, key: key)
        }

        undoStack.append(RevokeBackup(
            id: UUID(),
            grantTitle: grant.title,
            fileURL: grant.fileURL,
            backupURL: backupURL,
            timestamp: Date(),
            postEditDigest: Data(SHA256.hash(data: try Data(contentsOf: grant.fileURL)))
        ))

        scanNow()
    }

    func undoLastRevoke() throws {
        guard let backup = undoStack.last else { return }
        guard FileManager.default.fileExists(atPath: backup.backupURL.path) else {
            throw AccessAuditError.backupMissing(backup.backupURL)
        }
        guard Data(SHA256.hash(data: try Data(contentsOf: backup.fileURL))) == backup.postEditDigest else {
            throw AccessAuditError.changedSinceRevoke
        }
        let data = try Data(contentsOf: backup.backupURL)
        try data.write(to: backup.fileURL, options: .atomic)
        undoStack.removeLast()
        try? FileManager.default.removeItem(at: backup.backupURL)
        scanNow()
    }

    private func applyScanResults(_ found: [AccessGrant], alertOnNewHighRisk: Bool) {
        let previousHighIDs = Set(grants.filter { $0.risk == .high }.map(\.id))
        let sorted = Self.sortGrants(found)
        grants = sorted
        lastScanned = Date()

        if alertOnNewHighRisk {
            let newHigh = sorted.filter { $0.risk == .high && !previousHighIDs.contains($0.id) }
            if let first = newHigh.first {
                if newHigh.count == 1 {
                    recentChangeAlert = "New high-risk access detected: \(first.title) (\(first.tool.displayName))"
                } else {
                    recentChangeAlert = "\(newHigh.count) new high-risk access grants detected (including \(first.title))"
                }
            }
        }

        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    nonisolated private static func sortGrants(_ grants: [AccessGrant]) -> [AccessGrant] {
        grants.sorted { lhs, rhs in
            if lhs.risk != rhs.risk {
                return lhs.risk > rhs.risk
            }
            if lhs.tool.rawValue != rhs.tool.rawValue {
                return lhs.tool.rawValue < rhs.tool.rawValue
            }
            return lhs.title < rhs.title
        }
    }

    nonisolated private static func backupTimestampString(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date).replacingOccurrences(of: ":", with: "-")
    }

    // MARK: - Global Audit

    nonisolated static func auditGlobalAccess(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [AccessGrant] {
        var results: [AccessGrant] = []
        results.append(contentsOf: auditClaude(homeDir: homeDir))
        results.append(contentsOf: auditCodex(homeDir: homeDir))
        results.append(contentsOf: auditCodex(homeDir: homeDir, secondary: true))
        results.append(contentsOf: auditOpenCode(homeDir: homeDir))
        results.append(contentsOf: auditGemini(homeDir: homeDir))
        return sortGrants(results)
    }

    nonisolated private static func auditClaude(homeDir: URL) -> [AccessGrant] {
        var grants: [AccessGrant] = []
        let files: [URL] = [
            homeDir.appendingPathComponent(".claude/settings.json"),
            homeDir.appendingPathComponent(".claude/settings.local.json"),
            homeDir.appendingPathComponent(".claude.json")
        ]

        let normalizedHome = homeDir.standardizedFileURL.path

        for url in files {
            guard let json = readJSONObject(at: url) else { continue }

            // permissions.allow & permissions.defaultMode
            if let permissions = json["permissions"] as? [String: Any] {
                if let allow = permissions["allow"] as? [String] {
                    for entry in allow {
                        let isHigh = entry.contains("Bash(*)")
                            || entry == "*"
                            || entry.contains("Bash(rm")
                            || entry.contains("Bash(sudo")
                        grants.append(AccessGrant(
                            id: "claude:perm:\(url.path):\(entry)",
                            tool: .claude,
                            kind: .permission,
                            risk: isHigh ? .high : .medium,
                            title: "Allow: \(entry)",
                            explanation: isHigh
                                ? "Broad or destructive shell command allowed without prompting."
                                : "Command or tool rule allowed without prompting.",
                            fileURL: url,
                            revokeAction: .removeJSONArrayEntry(fileURL: url, keyPath: ["permissions", "allow"], value: entry)
                        ))
                    }
                }

                if let defaultMode = permissions["defaultMode"] as? String,
                   defaultMode == "bypassPermissions" || defaultMode == "dontAsk" {
                    grants.append(AccessGrant(
                        id: "claude:bypass:\(url.path):\(defaultMode)",
                        tool: .claude,
                        kind: .bypassMode,
                        risk: .high,
                        title: "Default mode: \(defaultMode)",
                        explanation: "Skips permission prompts globally in Claude Code.",
                        fileURL: url,
                        revokeAction: .removeJSONObjectKey(fileURL: url, keyPath: ["permissions"], key: "defaultMode")
                    ))
                }
            }

            // mcpServers
            if let mcpServers = json["mcpServers"] as? [String: Any] {
                for (name, value) in mcpServers {
                    let config = value as? [String: Any]
                    let hasSecret = dictContainsSecretKey(config?["env"] as? [String: Any])
                    grants.append(AccessGrant(
                        id: "claude:mcp:\(url.path):\(name)",
                        tool: .claude,
                        kind: .mcpServer,
                        risk: hasSecret ? .high : .medium,
                        title: "MCP: \(name)",
                        explanation: hasSecret
                            ? "MCP server configured with credential/token environment variables."
                            : "External MCP server enabled globally.",
                        fileURL: url,
                        revokeAction: .removeJSONObjectKey(fileURL: url, keyPath: ["mcpServers"], key: name)
                    ))
                }
            }

            // hooks
            if let hooks = json["hooks"] as? [String: Any] {
                for name in hooks.keys {
                    grants.append(AccessGrant(
                        id: "claude:hook:\(url.path):\(name)",
                        tool: .claude,
                        kind: .hook,
                        risk: .medium,
                        title: "Hook: \(name)",
                        explanation: "Lifecycle hook runs local commands automatically.",
                        fileURL: url,
                        revokeAction: .removeJSONObjectKey(fileURL: url, keyPath: ["hooks"], key: name)
                    ))
                }
            }

            // projects in ~/.claude.json
            if url.lastPathComponent == ".claude.json",
               let projects = json["projects"] as? [String: Any] {
                for (path, value) in projects {
                    guard let meta = value as? [String: Any],
                          meta["hasTrustDialogAccepted"] as? Bool == true else { continue }
                    let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
                    let isHome = standardized == normalizedHome
                    grants.append(AccessGrant(
                        id: "claude:trust:\(url.path):\(path)",
                        tool: .claude,
                        kind: .trustedFolder,
                        risk: isHome ? .high : .low,
                        title: "Trusted: \(path)",
                        explanation: isHome
                            ? "Entire home directory is trusted in Claude Code."
                            : "Project directory trust dialog accepted.",
                        fileURL: url,
                        revokeAction: .removeJSONObjectKey(fileURL: url, keyPath: ["projects"], key: path)
                    ))
                }
            }
        }

        return grants
    }

    nonisolated private static func auditCodex(homeDir: URL, secondary: Bool = false) -> [AccessGrant] {
        let url = homeDir.appendingPathComponent(secondary ? ".codex_secondary/config.toml" : ".codex/config.toml")
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return [] }

        var grants: [AccessGrant] = []
        let lines = content.components(separatedBy: .newlines)

        enum CodexSection {
            case none
            case mcpServer(name: String)
            case mcpServerEnv(name: String)
            case project(path: String, header: String)
            case other
        }

        var currentSection: CodexSection = .none
        var mcpOrder: [String] = []
        var mcpSeen: Set<String> = []
        var mcpHasSensitiveEnv: Set<String> = []
        let sensitiveEnvKeywords = ["TOKEN", "KEY", "SECRET", "PAT", "PASSWORD"]

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") || line.isEmpty { continue }

            if line.hasPrefix("["), line.hasSuffix("]") {
                let header = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if header.hasPrefix("mcp_servers.") {
                    let remainder = String(header.dropFirst("mcp_servers.".count))
                    if remainder.hasSuffix(".env") {
                        let baseName = String(remainder.dropLast(".env".count))
                        if !baseName.isEmpty {
                            if mcpSeen.insert(baseName).inserted {
                                mcpOrder.append(baseName)
                            }
                            currentSection = .mcpServerEnv(name: baseName)
                        } else {
                            currentSection = .other
                        }
                    } else if !remainder.contains(".") {
                        if mcpSeen.insert(remainder).inserted {
                            mcpOrder.append(remainder)
                        }
                        currentSection = .mcpServer(name: remainder)
                    } else {
                        currentSection = .other
                    }
                } else if header.hasPrefix("projects.\"") && header.hasSuffix("\"") {
                    let start = header.index(header.startIndex, offsetBy: "projects.\"".count)
                    let end = header.index(before: header.endIndex)
                    let path = String(header[start..<end])
                    currentSection = .project(path: path, header: header)
                } else {
                    currentSection = .other
                }
                continue
            }

            if let (key, value) = parseTOMLKeyValue(line) {
                switch currentSection {
                case let .mcpServerEnv(name):
                    let upperKey = key.uppercased()
                    if sensitiveEnvKeywords.contains(where: { upperKey.contains($0) }) {
                        mcpHasSensitiveEnv.insert(name)
                    }
                case let .project(path, header):
                    if key == "trust_level" && value == "trusted" {
                        let isHomeOrRoot = path == homeDir.path || path == "/"
                        let displayPath: String
                        if path.hasPrefix(homeDir.path) {
                            displayPath = "~" + String(path.dropFirst(homeDir.path.count))
                        } else {
                            displayPath = path
                        }
                        grants.append(AccessGrant(
                            id: "codex:trusted:\(path)",
                            tool: .codex,
                            kind: .trustedFolder,
                            risk: isHomeOrRoot ? .high : .low,
                            title: "Trusted: \(displayPath)",
                            explanation: isHomeOrRoot
                                ? "Entire home directory is marked as trusted in Codex."
                                : "Directory is marked as trusted in Codex.",
                            fileURL: url,
                            revokeAction: .removeTOMLSection(fileURL: url, sectionHeader: header)
                        ))
                    }
                case .other, .mcpServer: break
                case .none:
                    if key == "approval_policy" && value == "never" {
                        grants.append(AccessGrant(
                            id: "codex:bypass:approval_policy",
                            tool: .codex,
                            kind: .bypassMode,
                            risk: .high,
                            title: "approval_policy = \"never\"",
                            explanation: "Codex executes actions without asking for approval.",
                            fileURL: url,
                            revokeAction: .removeTOMLLine(fileURL: url, key: "approval_policy")
                        ))
                    } else if key == "sandbox_mode" && value == "danger-full-access" {
                        grants.append(AccessGrant(
                            id: "codex:bypass:sandbox_mode",
                            tool: .codex,
                            kind: .bypassMode,
                            risk: .high,
                            title: "sandbox_mode = \"danger-full-access\"",
                            explanation: "Codex sandbox restrictions are disabled globally.",
                            fileURL: url,
                            revokeAction: .removeTOMLLine(fileURL: url, key: "sandbox_mode")
                        ))
                    }
                }
            }
        }

        for name in mcpOrder {
            let hasSensitiveEnv = mcpHasSensitiveEnv.contains(name)
            grants.append(AccessGrant(
                id: "codex:mcp:\(name)",
                tool: .codex,
                kind: .mcpServer,
                risk: hasSensitiveEnv ? .high : .medium,
                title: "MCP: \(name)",
                explanation: hasSensitiveEnv
                    ? "MCP server configured with credential/token environment keys in Codex."
                    : "External MCP server configured in Codex.",
                fileURL: url,
                revokeAction: .removeTOMLSection(fileURL: url, sectionHeader: "mcp_servers.\(name)")
            ))
        }

        guard secondary else { return grants }
        return grants.map {
            AccessGrant(id: "secondary:" + $0.id, tool: $0.tool, kind: $0.kind, risk: $0.risk,
                        title: "Secondary · " + $0.title, explanation: $0.explanation,
                        fileURL: $0.fileURL, revokeAction: $0.revokeAction)
        }
    }

    nonisolated private static func auditOpenCode(homeDir: URL) -> [AccessGrant] {
        let url = homeDir.appendingPathComponent(".config/opencode/opencode.json")
        guard let json = readJSONObject(at: url) else { return [] }

        var grants: [AccessGrant] = []

        if let mcp = json["mcp"] as? [String: Any] {
            for (name, value) in mcp {
                let config = value as? [String: Any]
                let hasSecret = dictContainsSecretKey(config?["env"] as? [String: Any])
                    || dictContainsSecretKey(config?["environment"] as? [String: Any])
                    || dictContainsSecretKey(config?["headers"] as? [String: Any])
                grants.append(AccessGrant(
                    id: "opencode:mcp:\(name)",
                    tool: .opencode,
                    kind: .mcpServer,
                    risk: hasSecret ? .high : .medium,
                    title: "MCP: \(name)",
                    explanation: hasSecret
                        ? "MCP server configured with credential/token environment or header keys."
                        : "External MCP server configured in OpenCode.",
                    fileURL: url,
                    revokeAction: .removeJSONObjectKey(fileURL: url, keyPath: ["mcp"], key: name)
                ))
            }
        }

        if let permission = json["permission"] as? [String: Any] {
            for key in ["bash", "edit"] {
                if let val = permission[key] as? String, val.lowercased() == "allow" {
                    grants.append(AccessGrant(
                        id: "opencode:perm:\(key)",
                        tool: .opencode,
                        kind: .permission,
                        risk: .high,
                        title: "Permission \(key): allow",
                        explanation: "Allows \(key) operations automatically without confirmation.",
                        fileURL: url,
                        revokeAction: .removeJSONObjectKey(fileURL: url, keyPath: ["permission"], key: key)
                    ))
                }
            }
        }

        return grants
    }

    nonisolated private static func auditGemini(homeDir: URL) -> [AccessGrant] {
        var grants: [AccessGrant] = []
        let files: [URL] = [
            homeDir.appendingPathComponent(".gemini/settings.json"),
            homeDir.appendingPathComponent(".gemini/antigravity/mcp_config.json")
        ]

        for url in files {
            guard let json = readJSONObject(at: url),
                  let mcpServers = json["mcpServers"] as? [String: Any] else { continue }

            for (name, value) in mcpServers {
                let config = value as? [String: Any]
                let hasSecret = dictContainsSecretKey(config?["env"] as? [String: Any])
                grants.append(AccessGrant(
                    id: "gemini:mcp:\(url.path):\(name)",
                    tool: .gemini,
                    kind: .mcpServer,
                    risk: hasSecret ? .high : .medium,
                    title: "MCP: \(name)",
                    explanation: hasSecret
                        ? "MCP server configured with credential/token environment variables."
                        : "External MCP server configured in Gemini / Antigravity.",
                    fileURL: url,
                    revokeAction: .removeJSONObjectKey(fileURL: url, keyPath: ["mcpServers"], key: name)
                ))
            }
        }

        return grants
    }

    // MARK: - Helpers

    nonisolated private static func dictContainsSecretKey(_ dict: [String: Any]?) -> Bool {
        guard let dict else { return false }
        let markers = ["TOKEN", "KEY", "SECRET", "PAT", "PASSWORD"]
        return dict.keys.contains { key in
            let upper = key.uppercased()
            return markers.contains { upper.contains($0) }
        }
    }

    nonisolated private static func readJSONObject(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any] else {
            return nil
        }
        return dict
    }

    nonisolated private static func mutateJSON(at url: URL, mutation: (inout [String: Any]) throws -> Void) throws {
        let data = try Data(contentsOf: url)
        guard var root = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw AccessAuditError.invalidJSONStructure("Root is not a JSON object.")
        }
        try mutation(&root)
        let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try encoded.write(to: url, options: .atomic)
    }

    nonisolated private static func removeEntry(_ value: String, at keyPath: [String], in dict: inout [String: Any]) throws {
        guard let first = keyPath.first else {
            throw AccessAuditError.invalidJSONStructure("Empty key path.")
        }
        if keyPath.count == 1 {
            guard var array = dict[first] as? [String] else {
                throw AccessAuditError.invalidJSONStructure("Expected string array at \(first).")
            }
            array.removeAll { $0 == value }
            dict[first] = array
            return
        }
        guard var nested = dict[first] as? [String: Any] else {
            throw AccessAuditError.invalidJSONStructure("Missing object at \(first).")
        }
        try removeEntry(value, at: Array(keyPath.dropFirst()), in: &nested)
        dict[first] = nested
    }

    nonisolated private static func removeKey(_ key: String, at keyPath: [String], in dict: inout [String: Any]) throws {
        if keyPath.isEmpty {
            dict.removeValue(forKey: key)
            return
        }
        let first = keyPath[0]
        guard var nested = dict[first] as? [String: Any] else {
            throw AccessAuditError.invalidJSONStructure("Missing object at \(first).")
        }
        try removeKey(key, at: Array(keyPath.dropFirst()), in: &nested)
        dict[first] = nested
    }

    nonisolated private static func parseTOMLKeyValue(_ line: String) -> (String, String)? {
        guard let eqIndex = line.firstIndex(of: "=") else { return nil }
        let key = line[..<eqIndex].trimmingCharacters(in: .whitespaces)
        var value = line[line.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        } else if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        return (key, value)
    }

    nonisolated private static func removeTOMLSection(at url: URL, sectionHeader: String) throws {
        let content = try String(contentsOf: url, encoding: .utf8)
        try validateEditableTOML(content)
        let lines = content.components(separatedBy: "\n")
        var output: [String] = []
        var skipping = false
        var inProject = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                let header = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if sectionHeader.hasPrefix("projects.") {
                    inProject = header == sectionHeader
                } else if header == sectionHeader || header.hasPrefix(sectionHeader + ".") {
                    skipping = true
                    continue
                } else {
                    skipping = false
                }
            }
            if inProject, let (key, value) = parseTOMLKeyValue(trimmed),
               key == "trust_level", value == "trusted" { continue }
            if !skipping {
                output.append(line)
            }
        }

        let updated = output.joined(separator: "\n")
        guard updated != content else { throw AccessAuditError.notRevocable }
        try Data(updated.utf8).write(to: url, options: .atomic)
    }

    nonisolated private static func removeTOMLLine(at url: URL, key: String) throws {
        let content = try String(contentsOf: url, encoding: .utf8)
        let lines = content.components(separatedBy: "\n")
        try validateEditableTOML(content)
        var root = true
        let filtered = lines.filter { rawLine in
            if rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("[") { root = false }
            guard root else { return true }
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let (k, _) = parseTOMLKeyValue(trimmed) else {
                return true
            }
            return k != key
        }
        let updated = filtered.joined(separator: "\n")
        guard updated != content else { throw AccessAuditError.notRevocable }
        try Data(updated.utf8).write(to: url, options: .atomic)
    }

    nonisolated private static func validateEditableTOML(_ content: String) throws {
        for raw in content.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard !line.contains(String(repeating: "\"", count: 3)),
                  !line.contains(String(repeating: "'", count: 3)),
                  !line.hasPrefix("[["),
                  line.hasPrefix("[") ? line.hasSuffix("]") : line.contains("=") else {
                throw AccessAuditError.invalidTOMLStructure("Complex syntax requires manual editing.")
            }
        }
    }
}
