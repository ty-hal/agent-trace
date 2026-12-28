import AppKit
import Foundation

@MainActor
final class UsageStore {
    static let shared = UsageStore()

    static let didChangeNotification = Notification.Name("AgentTraceUsageStoreDidChange")

    private(set) var states: [String: ProviderState] = [:]
    var lastUpdated: Date? { observedAt.values.max() }
    private(set) var lastAttempted: Date?
    private var scheduledProviders = Set<String>()
    private var observedAt: [String: Date] = [:]
    private(set) var isRefreshing = false

    let providers: [any UsageProvider]
    private let visible: (any UsageProvider) -> Bool
    private var sleepGeneration = 0

    private var timer: DispatchSourceTimer?
    private var isPausedForSleep = false
    private let minimumRefreshInterval: TimeInterval = 30
    private var observers: [NSObjectProtocol] = []

    init(providers: [any UsageProvider] = ProviderRegistry.all,
         visible: ((any UsageProvider) -> Bool)? = nil) {
        self.providers = providers
        self.visible = visible ?? { AppSettings.shared.isVisible($0) }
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

    func pauseForSleep() {
        guard !isPausedForSleep else { return }
        isPausedForSleep = true
        sleepGeneration += 1
        observedAt.removeAll()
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

    func schedulingUsage(_ id: String, now: Date) -> ProviderUsage? {
        QuotaPolicy.usable(states[id], observed: observedAt[id], now: now)
    }

    func monitorSchedules(_ ids: Set<String>, now: Date) {
        scheduledProviders = ids
        guard !isRefreshing, ids.contains(where: { schedulingUsage($0, now: now) == nil }),
              lastAttempted.map({ now.timeIntervalSince($0) >= minimumRefreshInterval }) ?? true else { return }
        Task { await refresh(only: ids) }
    }

    /// Non-forced refreshes are throttled to stay under Anthropic's rate limit.
    func refresh(force: Bool = false, only ids: Set<String>? = nil) async {
        guard !isRefreshing, !isPausedForSleep || (ids != nil && !scheduledProviders.isEmpty) else { return }
        if !force, let last = lastAttempted, Date().timeIntervalSince(last) < minimumRefreshInterval {
            return
        }
        let activeProviders = providers.filter { provider in
            ids?.contains(provider.id) ?? (visible(provider) || scheduledProviders.contains(provider.id))
        }
        guard !activeProviders.isEmpty else {
            if ids == nil { notifyChanged() }
            return
        }
        let generation = sleepGeneration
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
                guard generation == sleepGeneration else { continue }
                if case let .failed(message) = state {
                    states[id] = states[id]?.afterFailure(
                        message, credentialScope: scope, observedAt: observedAt[id]
                    ) ?? state
                    if case .failed = states[id] { observedAt[id] = nil }
                } else {
                    let timestamp = Date()
                    observedAt[id] = timestamp
                    ScheduleDoctor.recordObservation(provider: id, at: timestamp)
                    states[id] = state
                }
            }
        }
        guard generation == sleepGeneration else { return }
        lastAttempted = Date()
        if self === UsageStore.shared { UsageCLI.writeCachedSummary(store: self, settings: AppSettings.shared) }
    }

    func state(for provider: any UsageProvider) -> ProviderState {
        states[provider.id] ?? .loading
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
