import AppKit
import Foundation

@MainActor
final class UsageStore {
    static let shared = UsageStore()

    static let didChangeNotification = Notification.Name("AgentTraceUsageStoreDidChange")

    private(set) var states: [String: ProviderState] = [:]
    var lastUpdated: Date? { observedAt.values.max() }
    private(set) var lastAttempted: Date?
    private var observedAt: [String: Date] = [:]
    private(set) var isRefreshing = false

    let providers = ProviderRegistry.all

    private var timer: DispatchSourceTimer?
    private var isPausedForSleep = false
    private let minimumRefreshInterval: TimeInterval = 30
    private var observers: [NSObjectProtocol] = []

    init() {
        for provider in providers { states[provider.id] = .loading }
    }

    static func preview(states: [String: ProviderState], lastUpdated: Date) -> UsageStore {
        let store = UsageStore()
        store.states = states
        store.observedAt = states.compactMapValues { $0.displayedUsage == nil ? nil : lastUpdated }
        return store
    }

    func start() {
        Task { await refresh() }
        scheduleTimer(minutes: AppSettings.shared.refreshIntervalMinutes)

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AppSettings.refreshIntervalChangedNotification,
            object: AppSettings.shared,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleTimer(minutes: AppSettings.shared.refreshIntervalMinutes)
            }
        })
        observers.append(center.addObserver(
            forName: AppSettings.hiddenProvidersChangedNotification,
            object: AppSettings.shared,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.refresh(force: true)
            }
        })

        // Pause background polling while the display or system is asleep to eliminate idle wakeups.
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            observers.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pauseForSleep()
                }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resumeFromSleep()
                }
            })
        }
    }

    private func pauseForSleep() {
        guard !isPausedForSleep else { return }
        isPausedForSleep = true
        timer?.cancel()
        timer = nil
    }

    private func resumeFromSleep() {
        guard isPausedForSleep else { return }
        isPausedForSleep = false
        scheduleTimer(minutes: AppSettings.shared.refreshIntervalMinutes)
        Task { await refresh() }
    }

    private func scheduleTimer(minutes: Int) {
        timer?.cancel()
        timer = nil
        guard !isPausedForSleep else { return }
        let interval = TimeInterval(minutes * 60)
        let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        let leewaySeconds = max(5, Int(interval * 0.20))
        source.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(leewaySeconds))
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                await self?.refresh()
            }
        }
        source.resume()
        timer = source
    }

    /// Non-forced refreshes are throttled to stay under Anthropic's rate limit.
    func refresh(force: Bool = false) async {
        guard !isRefreshing else { return }
        if !force, let last = lastAttempted, Date().timeIntervalSince(last) < minimumRefreshInterval {
            return
        }
        let activeProviders = providers.filter { AppSettings.shared.isVisible($0) }
        guard !activeProviders.isEmpty else {
            notifyChanged()
            return
        }
        isRefreshing = true
        notifyChanged()
        defer {
            isRefreshing = false
            notifyChanged()
        }

        await withTaskGroup(of: (String, ProviderState, Int?).self) { group in
            for provider in activeProviders {
                group.addTask {
                    do {
                        let usage = try await provider.fetchUsage()
                        return (provider.id, .loaded(usage), nil)
                    } catch {
                        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        return (provider.id, .failed(message), (error as? ScopedUsageFailure)?.credentialScope)
                    }
                }
            }
            for await (id, state, scope) in group {
                if case let .failed(message) = state {
                    states[id] = states[id]?.afterFailure(
                        message, credentialScope: scope, observedAt: observedAt[id]
                    ) ?? state
                    if case .failed = states[id] { observedAt[id] = nil }
                } else {
                    observedAt[id] = Date()
                    states[id] = state
                }
            }
        }
        lastAttempted = Date()
        UsageCLI.writeCachedSummary(store: self, settings: AppSettings.shared)
    }

    func state(for provider: any UsageProvider) -> ProviderState {
        states[provider.id] ?? .loading
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
