import Foundation

struct CodexProvider: UsageProvider {
    let id: String
    let displayName: String
    let logoResource = "codex"
    let homeDirectory: URL?

    init(
        id: String = "codex",
        displayName: String = "Codex",
        homeDirectory: URL? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.homeDirectory = homeDirectory
    }

    var identity: (accountID: String?, email: String?)? {
        CodexAuth.identity(in: homeDirectory)
    }

    func fetchUsage() async throws -> ProviderUsage {
        let homeURL = homeDirectory ?? CodexAuth.homeURL()
        var creds = try CodexAuth.load(from: homeURL)
        do {
            return try await fetchScopedUsage(credential: creds.accessToken) {
                try await Self.fetch(with: creds)
            }
        } catch ProviderError.tokenExpired {
            creds = try await CodexAuth.refresh(creds, homeURL: homeURL)
            return try await fetchScopedUsage(credential: creds.accessToken) {
                try await Self.fetch(with: creds)
            }
        }
    }

    private static func fetch(with creds: CodexAuth.Credentials) async throws -> ProviderUsage {
        let response = try await CodexUsageAPI.fetch(
            accessToken: creds.accessToken,
            accountId: creds.accountId)
        var usage = response.providerUsage
        let summaryCount = usage.resetCredits?.availableCount
        if summaryCount == 0 {
            await CodexResetCreditsCache.shared.clear(accountId: creds.accountId)
            return usage
        }
        if let cached = await CodexResetCreditsCache.shared.validEntry(
            accountId: creds.accountId,
            expectedCount: summaryCount)
        {
            usage.resetCredits = cached
            return usage
        }
        guard await !CodexResetCreditsCache.shared.isBackedOff(accountId: creds.accountId) else {
            return usage
        }
        do {
            let credits = try await CodexResetCreditsAPI.fetch(
                accessToken: creds.accessToken,
                accountId: creds.accountId,
                fallbackCount: summaryCount)
            await CodexResetCreditsCache.shared.store(credits, accountId: creds.accountId)
            usage.resetCredits = credits
        } catch let CodexResetCreditsAPI.FetchError.backoff(seconds) {
            await CodexResetCreditsCache.shared.setBackoff(seconds: seconds, accountId: creds.accountId)
        } catch {
            // Reset-credit details are supplemental; quota data remains useful if this endpoint fails.
        }
        return usage
    }
}

// MARK: - auth.json

enum CodexAuth {
    struct Credentials: Sendable, Equatable {
        var accessToken: String
        var refreshToken: String
        var accountId: String?
    }

    static func homeURL(environment: [String: String] = ProcessInfo.processInfo.environment,
                        root: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let secondary = root.appendingPathComponent(".codex_secondary").resolvingSymlinksInPath()
        let primary = root.appendingPathComponent(".codex")
        // T3 injects the current agent's home. Never register the secondary twice.
        guard let path = (environment["AGENT_TRACE_PRIMARY_CODEX_HOME"] ?? environment["CODEX_HOME"])?.nonBlank,
              path.hasPrefix("/") else { return primary }
        let candidate = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        return candidate.path == secondary.standardizedFileURL.path ? primary : candidate
    }

    static func authURL(in homeURL: URL? = nil) -> URL {
        (homeURL ?? Self.homeURL()).appendingPathComponent("auth.json")
    }

    static func load(from homeURL: URL? = nil) throws -> Credentials {
        let url = authURL(in: homeURL)
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = root["tokens"] as? [String: Any],
              let access = tokens["access_token"] as? String, !access.isEmpty
        else { throw ProviderError.notSignedIn(cli: "codex") }

        let refresh = tokens["refresh_token"] as? String ?? ""
        let accountId = (tokens["account_id"] as? String) ?? accountIdFromIDToken(tokens["id_token"] as? String)
        return Credentials(accessToken: access, refreshToken: refresh, accountId: accountId)
    }

    static func refresh(_ creds: Credentials, homeURL: URL? = nil) async throws -> Credentials {
        let home = (homeURL ?? Self.homeURL()).resolvingSymlinksInPath()
        return try await RefreshCoordinator.shared.run(home: home, credentials: creds) {
            try await rotate(creds, homeURL: home)
        }
    }

    private static func rotate(_ creds: Credentials, homeURL: URL) async throws -> Credentials {
        guard try load(from: homeURL) == creds else { return try load(from: homeURL) }
        guard !creds.refreshToken.isEmpty else { throw ProviderError.tokenExpired(cli: "codex") }

        var request = URLRequest(url: URL(string: "https://auth.openai.com/oauth/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_id": "app_EMoamEEZ73f0CkXaXp7hrann",
            "grant_type": "refresh_token",
            "refresh_token": creds.refreshToken,
            "scope": "openid profile email",
        ])

        let (data, response) = try await NetworkClient.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw ProviderError.tokenExpired(cli: "codex") }

        var updated = creds
        updated.accessToken = json["access_token"] as? String ?? creds.accessToken
        updated.refreshToken = json["refresh_token"] as? String ?? creds.refreshToken
        try writeBack(updated, replacing: creds, newIDToken: json["id_token"] as? String, to: homeURL)
        return updated
    }

    static func writeBack(_ creds: Credentials, replacing original: Credentials,
                          newIDToken: String?, to homeURL: URL) throws {
        let url = authURL(in: homeURL)
        let data = try Data(contentsOf: url)
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var tokens = root["tokens"] as? [String: Any],
              try load(from: homeURL) == original else {
            throw ProviderError.transient("Codex login changed during refresh. Refresh usage again.")
        }
        tokens["access_token"] = creds.accessToken
        tokens["refresh_token"] = creds.refreshToken
        if let newIDToken { tokens["id_token"] = newIDToken }
        if let accountId = creds.accountId { tokens["account_id"] = accountId }
        root["tokens"] = tokens
        root["last_refresh"] = ISO8601DateFormatter().string(from: Date())

        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted])
        guard try Data(contentsOf: url) == data else {
            throw ProviderError.transient("Codex credentials changed during refresh.")
        }
        try out.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func idTokenClaims(_ idToken: String?) -> [String: Any]? {
        guard let idToken else { return nil }
        let parts = idToken.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func accountIdFromIDToken(_ idToken: String?) -> String? {
        let auth = idTokenClaims(idToken)?["https://api.openai.com/auth"] as? [String: Any]
        return auth?["chatgpt_account_id"] as? String
    }

    /// Who is signed in at `homeURL` (nil home = the default Codex home).
    static func identity(in homeURL: URL? = nil) -> (accountID: String?, email: String?)? {
        guard let data = try? Data(contentsOf: authURL(in: homeURL)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = root["tokens"] as? [String: Any]
        else { return nil }
        let idToken = tokens["id_token"] as? String
        let accountID = (tokens["account_id"] as? String) ?? accountIdFromIDToken(idToken)
        return (accountID, idTokenClaims(idToken)?["email"] as? String)
    }
}

// MARK: - wham/usage endpoint

enum CodexUsageAPI {
    private static let url = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    struct Response: Decodable {
        let planType: String?
        let rateLimit: RateLimit?
        let resetCredits: ResetCredits?

        enum CodingKeys: String, CodingKey {
            case planType = "plan_type"
            case rateLimit = "rate_limit"
            case resetCredits = "rate_limit_reset_credits"
        }

        var providerUsage: ProviderUsage {
            let primary = rateLimit?.primaryWindow
            let secondary = rateLimit?.secondaryWindow
            let windows = [primary, secondary].compactMap { $0 }
            // A lone limit can be promoted to `primary_window`, so classify by duration when present.
            let hasDurationMetadata = windows.contains { $0.limitWindowSeconds != nil }

            let fiveHour: UsageWindow?
            let weekly: UsageWindow?
            if hasDurationMetadata {
                fiveHour = windows.first { $0.kind == .fiveHour }?.usageWindow
                weekly = windows.first { $0.kind == .weekly }?.usageWindow
            } else {
                fiveHour = primary?.usageWindow
                weekly = secondary?.usageWindow
            }

            var usage = ProviderUsage(
                fiveHour: fiveHour,
                weekly: weekly,
                planLabel: planType?.capitalized)
            if let count = resetCredits?.availableCount, count >= 0 {
                usage.resetCredits = UsageResetCredits(availableCount: count, expirations: [])
            }
            return usage
        }

        struct ResetCredits: Decodable {
            let availableCount: Int?

            enum CodingKeys: String, CodingKey {
                case availableCount = "available_count"
            }
        }

        struct RateLimit: Decodable {
            let primaryWindow: Window?
            let secondaryWindow: Window?

            enum CodingKeys: String, CodingKey {
                case primaryWindow = "primary_window"
                case secondaryWindow = "secondary_window"
            }
        }

        struct Window: Decodable {
            let usedPercent: Double?
            let resetAt: Double?
            let limitWindowSeconds: Double?

            enum CodingKeys: String, CodingKey {
                case usedPercent = "used_percent"
                case resetAt = "reset_at"
                case limitWindowSeconds = "limit_window_seconds"
            }

            enum Kind {
                case fiveHour
                case weekly
            }

            var kind: Kind? {
                switch limitWindowSeconds {
                case 5 * 60 * 60:
                    return .fiveHour
                case 7 * 24 * 60 * 60:
                    return .weekly
                default:
                    return nil
                }
            }

            var usageWindow: UsageWindow? {
                guard let used = usedPercent else { return nil }
                return UsageWindow(usedPercent: used, resetsAt: resetAt.map { Date(timeIntervalSince1970: $0) })
            }
        }
    }

    static func fetch(accessToken: String, accountId: String?) async throws -> Response {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("AgentTrace", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountId, !accountId.isEmpty {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        let (data, response) = try await NetworkClient.session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200...299:
            return try NetworkClient.decoder.decode(Response.self, from: data)
        case 401, 403:
            throw ProviderError.tokenExpired(cli: "codex")
        case 429:
            throw ProviderError.transient("Rate limited by Codex. Try again shortly.")
        case 408, 500...599:
            throw ProviderError.transient("Codex usage error: HTTP \(code)")
        default:
            throw ProviderError.message("Codex usage error: HTTP \(code)")
        }
    }
}

// MARK: - Read-only banked reset inventory

actor CodexResetCreditsCache {
    static let shared = CodexResetCreditsCache()
    private static let ttl: TimeInterval = 15 * 60

    private struct Entry {
        let accountId: String?
        let value: UsageResetCredits
        let fetchedAt: Date
    }

    private var entries: [String: Entry] = [:]
    private var backoffUntilByAccount: [String: Date] = [:]

    private static func cacheKey(for accountId: String?) -> String {
        accountId ?? ""
    }

    func validEntry(accountId: String?, expectedCount: Int?, now: Date = Date()) -> UsageResetCredits? {
        let key = Self.cacheKey(for: accountId)
        guard let entry = entries[key],
              entry.accountId == accountId,
              now.timeIntervalSince(entry.fetchedAt) < Self.ttl
        else { return nil }
        if let expectedCount, entry.value.availableCount != expectedCount {
            return nil
        }
        let hasExpired = entry.value.expirations.contains { expiration in
            if let expiration { return expiration <= now }
            return false
        }
        return hasExpired ? nil : entry.value
    }

    func store(_ credits: UsageResetCredits, accountId: String?, now: Date = Date()) {
        let key = Self.cacheKey(for: accountId)
        entries[key] = Entry(accountId: accountId, value: credits, fetchedAt: now)
        backoffUntilByAccount[key] = nil
    }

    func clear(accountId: String? = nil) {
        if let accountId {
            entries[Self.cacheKey(for: accountId)] = nil
        } else {
            entries.removeAll()
        }
    }

    func isBackedOff(accountId: String? = nil, now: Date = Date()) -> Bool {
        guard let backoffUntil = backoffUntilByAccount[Self.cacheKey(for: accountId)] else { return false }
        return now < backoffUntil
    }

    func setBackoff(seconds: TimeInterval, accountId: String? = nil, now: Date = Date()) {
        backoffUntilByAccount[Self.cacheKey(for: accountId)] = now.addingTimeInterval(seconds)
    }
}

enum CodexResetCreditsAPI {
    private static let url = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")!

    enum FetchError: Error {
        case backoff(TimeInterval)
    }

    static func fetch(accessToken: String, accountId: String?, fallbackCount: Int?) async throws -> UsageResetCredits {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("Codex Desktop", forHTTPHeaderField: "originator")
        request.setValue("CODEX", forHTTPHeaderField: "OAI-Product-Sku")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountId, !accountId.isEmpty {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        let (data, response) = try await NetworkClient.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.message("Codex reset-credit details are unavailable.")
        }
        switch http.statusCode {
        case 200..<300:
            break
        case 429:
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 300
            throw FetchError.backoff(min(max(retryAfter, 60), 3600))
        case 403, 404:
            throw FetchError.backoff(15 * 60)
        default:
            throw ProviderError.message("Codex reset-credit details are unavailable.")
        }
        let result = try NetworkClient.decoder.decode(Response.self, from: data)
        let availableCredits = (result.credits ?? []).filter {
            $0.status?.caseInsensitiveCompare("available") == .orderedSame
        }
        let count = result.availableCount ?? (result.credits == nil ? fallbackCount : availableCredits.count) ?? 0
        guard count >= 0 else {
            throw ProviderError.message("Codex returned an invalid reset-credit count.")
        }
        return UsageResetCredits(
            availableCount: count,
            expirations: availableCredits.map { $0.expiresAt?.date })
    }

    private struct Response: Decodable {
        let availableCount: Int?
        let credits: [Credit]?

        enum CodingKeys: String, CodingKey {
            case availableCount
            case availableCountSnakeCase = "available_count"
            case credits
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            availableCount = try container.decodeIfPresent(Int.self, forKey: .availableCount)
                ?? container.decodeIfPresent(Int.self, forKey: .availableCountSnakeCase)
            credits = try container.decodeIfPresent([Credit].self, forKey: .credits)
        }
    }

    private struct Credit: Decodable {
        let status: String?
        let expiresAt: Timestamp?

        enum CodingKeys: String, CodingKey {
            case status
            case expiresAt
            case expiresAtSnakeCase = "expires_at"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try container.decodeIfPresent(String.self, forKey: .status)
            expiresAt = try container.decodeIfPresent(Timestamp.self, forKey: .expiresAt)
                ?? container.decodeIfPresent(Timestamp.self, forKey: .expiresAtSnakeCase)
        }
    }

    private struct Timestamp: Decodable {
        let date: Date?

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let seconds = try? value.decode(Double.self) {
                date = Date(timeIntervalSince1970: seconds)
            } else if let string = try? value.decode(String.self) {
                if let seconds = Double(string) {
                    date = Date(timeIntervalSince1970: seconds)
                } else {
                    date = ISO8601Timestamp.date(from: string)
                }
            } else {
                date = nil
            }
        }
    }
}

private actor RefreshCoordinator {
    static let shared = RefreshCoordinator()
    private var active: [String: Task<CodexAuth.Credentials, Error>] = [:]

    func run(home: URL, credentials: CodexAuth.Credentials,
             rotate: @escaping @Sendable () async throws -> CodexAuth.Credentials) async throws -> CodexAuth.Credentials {
        if let task = active[home.path] {
            _ = try await task.value
            let current = try CodexAuth.load(from: home)
            guard current.accountId == credentials.accountId else {
                throw ProviderError.transient("Codex account switched during refresh.")
            }
            return current
        }
        let task = Task { try await rotate() }
        active[home.path] = task
        defer { active[home.path] = nil }
        return try await task.value
    }
}
