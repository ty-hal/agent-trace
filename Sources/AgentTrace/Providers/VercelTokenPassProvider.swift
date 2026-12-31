import Foundation

struct VercelTokenPassProvider: UsageProvider {
    let id = "vercel"
    let displayName = "Vercel"
    let logoResource = "vercel"

    func fetchUsage() async throws -> ProviderUsage {
        let key = try VercelTokenPassAuth.loadAPIKey()
        return try await fetchScopedUsage(credential: key) {
            try await VercelTokenPassAPI.fetch(apiKey: key).providerUsage
        }
    }
}

// MARK: - Credentials

enum VercelTokenPassAuth {
    static let keychainService = "Vercel AI Gateway"

    static func loadAPIKey() throws -> String {
        if let env = ProcessInfo.processInfo.environment["AI_GATEWAY_API_KEY"]?.nonBlank { return env }
        if let data = Keychain.readGenericPasswordViaSecurityCLI(service: keychainService),
           let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).nonBlank {
            return key
        }
        if let data = Keychain.readGenericPassword(service: keychainService),
           let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).nonBlank {
            return key
        }
        if let key = LoginShellEnv.value("AI_GATEWAY_API_KEY")?.nonBlank { return key }
        throw ProviderError.notSignedIn(cli: "npx vercel@latest token-pass setup --agent opencode")
    }
}

// MARK: - AI Gateway /v1/credits

enum VercelTokenPassAPI {
    private static let url = URL(string: "https://ai-gateway.vercel.sh/v1/credits")!

    struct Response: Decodable {
        let balance: String?
        let tokenPass: TokenPass?
        let totalUsed: String?

        enum CodingKeys: String, CodingKey {
            case balance
            case tokenPass = "token_pass"
            case totalUsed = "total_used"
        }

        var providerUsage: ProviderUsage {
            ProviderUsage(
                fiveHour: tokenPass?.window?.usageWindow,
                weekly: nil,
                monthly: tokenPass?.monthlyWindow,
                planLabel: "Token Pass"
            )
        }

        struct TokenPass: Decodable {
            let granted: String?
            let remaining: String?
            let resetsAt: String?
            let window: Window?

            enum CodingKeys: String, CodingKey {
                case granted
                case remaining
                case resetsAt = "resets_at"
                case window
            }

            var monthlyWindow: UsageWindow? {
                guard let grantedVal = granted.flatMap(Double.init),
                      grantedVal > 0,
                      let remainingVal = remaining.flatMap(Double.init)
                else { return nil }
                let used = max(0, grantedVal - remainingVal)
                let percent = min(100, (used / grantedVal) * 100)
                return UsageWindow(usedPercent: percent, resetsAt: ISO8601Timestamp.date(from: resetsAt))
            }
        }

        struct Window: Decodable {
            let limit: String?
            let used: String?
            let resetsAt: String?

            enum CodingKeys: String, CodingKey {
                case limit
                case used
                case resetsAt = "resets_at"
            }

            var usageWindow: UsageWindow? {
                guard let limitVal = limit.flatMap(Double.init),
                      limitVal > 0,
                      let usedVal = used.flatMap(Double.init)
                else { return nil }
                let percent = min(100, max(0, (usedVal / limitVal) * 100))
                return UsageWindow(usedPercent: percent, resetsAt: ISO8601Timestamp.date(from: resetsAt))
            }
        }
    }

    static func fetch(apiKey: String) async throws -> Response {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("AgentTrace", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await NetworkClient.session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200...299:
            return try NetworkClient.decoder.decode(Response.self, from: data)
        case 401, 403:
            throw ProviderError.notSignedIn(cli: "npx vercel@latest token-pass setup --agent opencode")
        case 429:
            throw ProviderError.transient("Rate limited by Vercel AI Gateway. Try again shortly.")
        case 408, 500...599:
            throw ProviderError.transient("Vercel AI Gateway error: HTTP \(code)")
        default:
            throw ProviderError.message("Vercel AI Gateway error: HTTP \(code)")
        }
    }
}
