import Darwin
import Foundation

/// Chooses which Codex account the popover shows by default: the one with a working/waiting
/// session, else the one whose credential was used by the most recent session.
enum CodexAccountSelection {
    static let primaryID = "codex"
    static let secondaryID = "codex-secondary"

    private struct FileStamp: Equatable {
        let path: String
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: Int64
        let inode: UInt64
    }

    private struct CacheState {
        var stamp: FileStamp?
        var mappedInstances: [String: String] = [:]
    }

    private static let lock = NSLock()
    private static var cache = CacheState()

    /// Maps a T3 provider instance id to an Agent Trace Codex provider id (nil if not Codex).
    static func accountID(forInstance raw: String, settingsInstances: [String: Any]? = nil) -> String? {
        if let settingsInstances {
            return classifyInstance(raw: raw, instances: settingsInstances)
        }
        let mapped = loadCachedInstanceMap()
        if let cached = mapped[raw] {
            return cached.isEmpty ? nil : cached
        }
        let value = raw.lowercased()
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
        let availableSet = Set(available)
        let mapped: [String: String]? = settingsInstances == nil ? loadCachedInstanceMap() : nil

        var bestIdle: (id: String, updatedAt: Date)?
        for session in sessions {
            let id: String?
            if let settingsInstances {
                id = classifyInstance(raw: session.providerID, instances: settingsInstances)
            } else if let mapped, let cached = mapped[session.providerID] {
                id = cached.isEmpty ? nil : cached
            } else {
                let value = session.providerID.lowercased()
                id = value.hasPrefix("codex") ? (value.contains("secondary") ? secondaryID : primaryID) : nil
            }
            guard let id, availableSet.contains(id) else { continue }
            if session.state == .working || session.state == .waitingForInput {
                return id
            }
            let updatedAt = session.updatedAt ?? .distantPast
            if bestIdle == nil || updatedAt > bestIdle!.updatedAt {
                bestIdle = (id, updatedAt)
            }
        }
        return bestIdle?.id
    }

    private static func classifyInstance(raw: String, instances: [String: Any]) -> String? {
        let value = raw.lowercased()
        if let instance = instances[raw] as? [String: Any] {
            guard (instance["driver"] as? String) == "codex" else { return nil }
            if containsSecondaryPath(instance) {
                return secondaryID
            }
            return value.contains("secondary") ? secondaryID : primaryID
        }
        guard value.hasPrefix("codex") else { return nil }
        return value.contains("secondary") ? secondaryID : primaryID
    }

    private static func containsSecondaryPath(_ object: Any) -> Bool {
        if let str = object as? String {
            return str.localizedCaseInsensitiveContains(".codex_secondary")
        }
        if let dict = object as? [String: Any] {
            return dict.values.contains(where: containsSecondaryPath)
        }
        if let array = object as? [Any] {
            return array.contains(where: containsSecondaryPath)
        }
        return false
    }

    private static func fileStamp(at path: String) -> FileStamp? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return FileStamp(
            path: path,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            size: st.st_size,
            inode: st.st_ino
        )
    }

    private static func loadCachedInstanceMap() -> [String: String] {
        let home = ProcessInfo.processInfo.environment["T3CODE_HOME"]
            .map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3")
        let path = home.appendingPathComponent("userdata/settings.json").path
        guard let stamp = fileStamp(at: path) else { return [:] }

        lock.lock()
        if cache.stamp == stamp {
            let result = cache.mappedInstances
            lock.unlock()
            return result
        }
        lock.unlock()

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let instances = (root["providerInstances"] ?? root["providers"]) as? [String: Any]
        else { return [:] }

        var mapped: [String: String] = [:]
        mapped.reserveCapacity(instances.count)
        for key in instances.keys {
            mapped[key] = classifyInstance(raw: key, instances: instances) ?? ""
        }

        lock.lock()
        cache.stamp = stamp
        cache.mappedInstances = mapped
        lock.unlock()
        return mapped
    }
}
