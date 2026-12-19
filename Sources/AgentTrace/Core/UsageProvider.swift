import Foundation

protocol UsageProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    var logoResource: String { get }

    func fetchUsage() async throws -> ProviderUsage
}

struct ScopedUsageFailure: LocalizedError {
    let credentialScope: Int
    let message: String

    var errorDescription: String? { message }
}

extension UsageProvider {
    // Keep only an in-process identifier. A changed credential invalidates the prior reading.
    func fetchScopedUsage(
        credential: String,
        fetch: () async throws -> ProviderUsage
    ) async throws -> ProviderUsage {
        let scope = credential.hashValue
        do {
            var usage = try await fetch()
            usage.credentialScope = scope
            return usage
        } catch ProviderError.transient(let message) {
            throw ScopedUsageFailure(credentialScope: scope, message: message)
        } catch let error as URLError where [
            .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
            .dnsLookupFailed, .notConnectedToInternet,
        ].contains(error.code) {
            throw ScopedUsageFailure(credentialScope: scope, message: error.localizedDescription)
        }
    }
}
