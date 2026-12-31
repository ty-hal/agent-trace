import Foundation

enum ProviderRegistry {
    /// Substring of the primary Codex account's email. Override with
    /// `defaults write <bundle-id> codexPrimaryEmailMatch <text>`.
    static let defaultCodexPrimaryMatch = "gamerkid1234560"

    static let all: [any UsageProvider] = {
        var providers: [any UsageProvider] = [ClaudeProvider()]
        providers.append(contentsOf: codexProviders())
        providers.append(OpenCodeProvider())
        providers.append(VercelTokenPassProvider())
        providers.append(AntigravityProvider())
        return providers
    }()

    /// Codex accounts are named by who is signed in, not by which home holds the login:
    /// the primary account is "Codex" and any other is "Codex 2".
    private static func codexProviders() -> [any UsageProvider] {
        let secondaryHome = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex_secondary")
        var homes: [(id: String, home: URL?)] = [("codex", nil)]
        if secondaryHome.resolvingSymlinksInPath().path != CodexAuth.homeURL().resolvingSymlinksInPath().path,
           FileManager.default.fileExists(atPath: CodexAuth.authURL(in: secondaryHome).path) {
            homes.append(("codex-secondary", secondaryHome))
        }
        let match = (UserDefaults.standard.string(forKey: "codexPrimaryEmailMatch") ?? defaultCodexPrimaryMatch)
            .lowercased()
        let isPrimary = { (home: URL?) -> Bool in
            (CodexAuth.identity(in: home)?.email ?? "").lowercased().contains(match)
        }
        let ordered = homes.filter { isPrimary($0.home) } + homes.filter { !isPrimary($0.home) }
        return ordered.enumerated().map { index, entry in
            CodexProvider(
                id: entry.id,
                displayName: index == 0 ? "Codex" : "Codex \(index + 1)",
                homeDirectory: entry.home)
        }
    }
}
