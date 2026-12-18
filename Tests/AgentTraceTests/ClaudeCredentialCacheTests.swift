import Foundation
import Testing
@testable import AgentTrace

struct ClaudeCredentialCacheTests {
    @Test func testCredentialRejectionAllowsFallback() {
        #expect(ClaudeProvider.allowsCredentialFallback(
            after: ProviderError.tokenExpired(cli: "claude")))
    }

    @Test func testTransientFailureDoesNotAllowFallback() {
        #expect(!ClaudeProvider.allowsCredentialFallback(
            after: ProviderError.message("Rate limited by Anthropic.")))
        #expect(!ClaudeProvider.allowsCredentialFallback(
            after: URLError(.notConnectedToInternet)))
    }

    @Test func testEmptyLookupIsNotCached() async {
        let cache = CredentialCache()
        let loads = LockedCounter()

        let empty = await cache.current {
            loads.increment()
            return []
        }
        #expect(empty.isEmpty)

        let signedIn = credential(token: "new-token")
        let refreshed = await cache.current {
            loads.increment()
            return [signedIn]
        }

        #expect(refreshed.map(\.accessToken) == ["new-token"])
        #expect(loads.value == 2)
    }

    @Test func testChangedSourceReloadsUnexpiredCache() async {
        let cache = CredentialCache()
        let loads = LockedCounter()
        let oldAccount = credential(
            token: "old-account",
            expiresAt: Date().addingTimeInterval(8 * 60 * 60))

        _ = await cache.current(sourceVersion: "before-login") {
            loads.increment()
            return [oldAccount]
        }
        let unchanged = await cache.current(sourceVersion: "before-login") {
            loads.increment()
            return []
        }
        let newAccount = credential(token: "new-account")
        let afterLogin = await cache.current(sourceVersion: "after-login") {
            loads.increment()
            return [newAccount]
        }

        #expect(unchanged.map(\.accessToken) == ["old-account"])
        #expect(afterLogin.map(\.accessToken) == ["new-account"])
        #expect(loads.value == 2)
    }

    @Test func testExpiredOnlyLookupIsNotCached() async {
        let cache = CredentialCache()
        let loads = LockedCounter()
        let expired = credential(
            token: "expired-token",
            expiresAt: Date().addingTimeInterval(-60))

        _ = await cache.current {
            loads.increment()
            return [expired]
        }
        let rotated = credential(token: "rotated-token")
        let refreshed = await cache.current {
            loads.increment()
            return [rotated]
        }

        #expect(refreshed.map(\.accessToken) == ["rotated-token"])
        #expect(loads.value == 2)
    }

    @Test func testExpiredCredentialDoesNotInvalidateUsableFallbackCache() async {
        let cache = CredentialCache()
        let primaryLoads = LockedCounter()
        let desktopLoads = LockedCounter()
        let expired = credential(
            token: "stale-cli",
            expiresAt: Date().addingTimeInterval(-60))
        let rejectedButUnexpired = credential(
            token: "rejected-cli",
            expiresAt: Date().addingTimeInterval(10 * 60))
        let desktop = credential(
            token: "desktop-token",
            expiresAt: Date().addingTimeInterval(20 * 60))

        _ = await cache.current {
            primaryLoads.increment()
            return [expired, rejectedButUnexpired]
        }
        let combined = await cache.includingDesktopFallback(
            primaryCandidates: [expired, rejectedButUnexpired]
        ) {
            desktopLoads.increment()
            return [desktop]
        }
        let cached = await cache.current {
            primaryLoads.increment()
            return []
        }

        #expect(combined.map(\.accessToken) == ["stale-cli", "rejected-cli", "desktop-token"])
        #expect(cached.map(\.accessToken) == ["stale-cli", "rejected-cli", "desktop-token"])
        #expect(primaryLoads.value == 1)
        #expect(desktopLoads.value == 1)
    }

    @Test func testEmptyDesktopFallbackIsRetried() async {
        let cache = CredentialCache()
        let desktopLoads = LockedCounter()
        let rejectedCLI = credential(token: "rejected-cli")

        _ = await cache.current { [rejectedCLI] }
        let first = await cache.includingDesktopFallback(
            primaryCandidates: [rejectedCLI]
        ) {
            desktopLoads.increment()
            return []
        }
        let desktop = credential(token: "desktop-token")
        let second = await cache.includingDesktopFallback(
            primaryCandidates: [rejectedCLI]
        ) {
            desktopLoads.increment()
            return [desktop]
        }

        #expect(first.map(\.accessToken) == ["rejected-cli"])
        #expect(second.map(\.accessToken) == ["rejected-cli", "desktop-token"])
        #expect(desktopLoads.value == 2)
    }

    private func credential(
        token: String,
        expiresAt: Date? = nil
    ) -> ClaudeProvider.Credentials {
        ClaudeProvider.Credentials(
            accessToken: token,
            expiresAt: expiresAt,
            planLabel: nil)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
