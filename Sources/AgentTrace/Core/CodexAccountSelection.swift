import Foundation

/// Chooses which Codex account the popover shows by default: the one with a working/waiting
/// session, else the one whose credential was used by the most recent session.
enum CodexAccountSelection {
    static let primaryID = "codex"
    static let secondaryID = "codex-secondary"

    /// Maps a T3 provider instance id to an Agent Trace Codex provider id (nil if not Codex).
    static func accountID(forInstance raw: String, settingsInstances: [String: Any]? = nil) -> String? {
        let value = raw.lowercased()
        let instances = settingsInstances ?? loadT3ProviderInstances()
        if let instance = instances[raw] as? [String: Any] {
            guard (instance["driver"] as? String) == "codex" else { return nil }
            if let data = try? JSONSerialization.data(withJSONObject: instance),
               let text = String(data: data, encoding: .utf8)?.lowercased(),
               text.contains(".codex_secondary") {
                return secondaryID
            }
            return value.contains("secondary") ? secondaryID : primaryID
        }
        guard value.hasPrefix("codex") else { return nil }
        return value.contains("secondary") ? secondaryID : primaryID
    }

    /// Manual choice wins; otherwise the account with an active/most recent session; else the first.
    static func resolve(available: [String], override: String?, sessions: [AgentSession]) -> String? {
        if let override, available.contains(override) { return override }
        return preferredAccountID(sessions: sessions, available: available) ?? available.first
    }

    static func preferredAccountID(
        sessions: [AgentSession],
        available: [String],
        settingsInstances: [String: Any]? = nil
    ) -> String? {
        let instances = settingsInstances ?? loadT3ProviderInstances()
        let matches = sessions.compactMap { session -> (String, AgentSession)? in
            guard let id = accountID(forInstance: session.providerID, settingsInstances: instances),
                  available.contains(id) else { return nil }
            return (id, session)
        }
        let active = matches.first { $0.1.state == .working || $0.1.state == .waitingForInput }
        if let active { return active.0 }
        return matches
            .max { ($0.1.updatedAt ?? .distantPast) < ($1.1.updatedAt ?? .distantPast) }?.0
    }

    private static func loadT3ProviderInstances() -> [String: Any] {
        let home = ProcessInfo.processInfo.environment["T3CODE_HOME"]
            .map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3")
        let url = home.appendingPathComponent("userdata/settings.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return (root["providerInstances"] ?? root["providers"]) as? [String: Any] ?? [:]
    }
}
