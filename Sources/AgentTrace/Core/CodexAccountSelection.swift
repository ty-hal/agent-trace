import Darwin
import Foundation

/// Chooses which Codex account the popover shows by default: the one with a working/waiting
/// session, else the one whose credential was used by the most recent session.
enum CodexAccountSelection {
    static let primaryID = "codex"
    static let secondaryID = "codex-secondary"

    struct Display {
        let choices: [CodexProvider]
        let shown: [CodexProvider]

        init(visible: [any UsageProvider], showAll: Bool, override: String?, sessions: [AgentSession]) {
            var seen = Set<String>()
            let accounts = visible.compactMap { $0 as? CodexProvider }.filter {
                guard let id = $0.identity?.accountID else { return true }
                return seen.insert(id).inserted
            }
            choices = accounts
            if showAll || accounts.count < 2 {
                shown = accounts
            } else {
                let selected = resolve(available: accounts.map(\.id), override: override, sessions: sessions)
                shown = accounts.filter { $0.id == selected }
            }
        }
    }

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

    static let secondaryT3Home = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".t3-secondary")
    static var secondaryT3Database: String {
        T3CodeSessionSource.defaultStateDatabasePath(environment: ["T3CODE_HOME": secondaryT3Home.path])
    }

    static var secondaryT3EnvironmentID: String? {
        T3CodeSessionSource.loadEnvironmentID(forDatabasePath: secondaryT3Database)
    }

    static func secondaryT3Identity() throws -> String {
        guard let secondary = home(for: secondaryID).flatMap({ CodexAuth.identity(in: $0) }),
              let email = secondary.email?.nonBlank?.lowercased(),
              let accountID = secondary.accountID?.nonBlank else {
            throw ContinuationRunnerError.codexRouting("Sign in to the secondary Codex home with your second subscription.")
        }
        if let primary = home(for: primaryID).flatMap({ CodexAuth.identity(in: $0) }),
           primary.email?.lowercased() == email || primary.accountID == accountID {
            throw ContinuationRunnerError.codexRouting("The primary and secondary Codex homes are signed in to the same account.")
        }
        return "\(accountID):\(email)"
    }

    static func secondaryT3Binding(for providerID: String, target: ContinuationTarget) throws -> (id: String, identity: String)? {
        guard providerID == secondaryID else { return nil }
        switch target {
        case .codexSession: return nil
        case .t3Webhook:
            throw ContinuationRunnerError.codexRouting("Choose a thread in the secondary T3 environment to use the second account.")
        case .t3Thread, .t3NewThread, .sameThreadAs:
            guard let id = secondaryT3EnvironmentID, !t3Instances(for: providerID).isEmpty else {
                throw ContinuationRunnerError.codexRouting("Start the secondary T3 environment with Scripts/t3-secondary.sh.")
            }
            return (id, try secondaryT3Identity())
        }
    }

    static func primaryT3Home(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let fallback = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3")
        guard let path = (environment["AGENT_TRACE_PRIMARY_T3_HOME"] ?? environment["T3CODE_HOME"])?.nonBlank,
              path.hasPrefix("/") else { return fallback }
        let candidate = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return candidate.path == secondaryT3Home.resolvingSymlinksInPath().path ? fallback : candidate
    }

    static func primaryEnvironment(for provider: String, target: ContinuationTarget) -> String? {
        guard provider == primaryID else { return nil }
        switch target {
        case .t3Thread, .t3NewThread, .sameThreadAs:
            return T3CodeSessionSource.loadEnvironmentID(forDatabasePath: SharedCheckout.database(for: provider))
        default: return nil
        }
    }

    private static var t3UserData: URL { primaryT3Home().appendingPathComponent("userdata") }

    static func home(for providerID: String) -> URL? {
        switch providerID {
        case primaryID: CodexAuth.homeURL()
        case secondaryID: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex_secondary")
        default: nil
        }
    }

    static func identityKey(for providerID: String) -> String? {
        guard let home = home(for: providerID), let identity = CodexAuth.identity(in: home) else { return nil }
        return identity.email?.lowercased() ?? identity.accountID
    }

    static func t3Instances(
        for providerID: String,
        settingsInstances: [String: Any]? = nil,
        settingsURL: URL? = nil
    ) -> [String] {
        guard let home = home(for: providerID) else { return [] }
        let isSecondary = providerID == secondaryID
        let userData = isSecondary ? secondaryT3Home.appendingPathComponent("userdata") : t3UserData
        let settingsPath = (settingsURL ?? userData.appendingPathComponent("settings.json")).path
        let instances = settingsInstances ?? readInstances(at: settingsPath)
        if isSecondary && settingsInstances == nil {
            // Project overrides and custom launchers can change which credentials the runtime uses.
            guard let data = FileManager.default.contents(atPath: settingsPath),
                  let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (settings["projectSettingsOverrides"] as? [String: Any] ?? [:]).isEmpty,
                  let instances else { return [] }
            let codexInstances = instances.filter { _, value in
                (value as? [String: Any])?["driver"] as? String == "codex"
            }
            guard codexInstances.count == 1,
                  let instance = codexInstances[primaryID] as? [String: Any],
                  let config = instance["config"] as? [String: Any],
                  ["shadowHomePath", "launchArgs", "binaryPath"].allSatisfy({
                      (config[$0] as? String)?.nonBlank == nil
                  }) else { return [] }
        }
        let candidates = instances ?? [primaryID: ["driver": "codex"]]
        return candidates.keys.sorted().filter { id in
            guard let entry = candidates[id] as? [String: Any],
                  entry["driver"] as? String == "codex", entry["enabled"] as? Bool != false else { return false }
            let config = entry["config"] as? [String: Any]
            let configuredHome = [config?["shadowHomePath"], config?["homePath"]]
                .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            let effectiveHome = configuredHome.map {
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
            } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            return effectiveHome.resolvingSymlinksInPath().standardizedFileURL.path
                == home.resolvingSymlinksInPath().standardizedFileURL.path
        }
    }

    static func defaultT3Model(for providerID: String = primaryID) -> String {
        let userData = providerID == secondaryID ? secondaryT3Home.appendingPathComponent("userdata") : t3UserData
        if let data = try? Data(contentsOf: userData.appendingPathComponent("model-manifest.json")),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let manifest = root["manifest"] as? [String: Any],
           let providers = manifest["providers"] as? [String: Any],
           let codex = providers["codex"] as? [String: Any],
           let defaults = codex["defaults"] as? [String: String],
           let model = defaults["chat"] { return model }
        return "gpt-6.2-sol"
    }

    private static func readInstances(at path: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (root["providerInstances"] ?? root["providers"]) as? [String: Any]
    }

    private static func loadCachedInstanceMap() -> [String: String] {
        let path = t3UserData.appendingPathComponent("settings.json").path
        guard let stamp = fileStamp(at: path) else { return [:] }

        lock.lock()
        if cache.stamp == stamp {
            let result = cache.mappedInstances
            lock.unlock()
            return result
        }
        lock.unlock()

        guard let instances = readInstances(at: path) else { return [:] }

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
