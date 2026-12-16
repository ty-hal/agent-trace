import AppKit
import Foundation

@MainActor
final class SessionStore {
    static let shared = SessionStore()

    static let didChangeNotification = Notification.Name("RunwaySessionStoreDidChange")

    /// Fired with `[AgentSession]` userInfo key `"sessions"` for real state transitions only.
    static let sessionsTransitionedNotification = Notification.Name("RunwaySessionsTransitioned")

    private(set) var sessions: [AgentSession] = []
    private(set) var lastUpdated: Date?
    private(set) var isRefreshing = false
    private(set) var isUnavailable = false

    /// When true, poll on the fast cadence even if no sessions are active.
    var isPopoverOpen = false {
        didSet {
            guard isPopoverOpen != oldValue else { return }
            rescheduleTimer()
        }
    }

    private let source: any SessionSource
    private var timer: DispatchSourceTimer?
    private var isPausedForSleep = false
    private var observers: [NSObjectProtocol] = []
    private var previousStates: [String: AgentSessionState] = [:]
    private var hasLoadedOnce = false
    private var onTransitions: (([AgentSession]) -> Void)?

    private let fastInterval: TimeInterval = 5
    private let relaxedInterval: TimeInterval = 15
    private let recentWindow: TimeInterval = 15 * 60
    private let recentCap = 5

    init(source: any SessionSource = T3CodeSessionSource()) {
        self.source = source
    }

    static func preview(sessions: [AgentSession], lastUpdated: Date = Date()) -> SessionStore {
        let store = SessionStore(source: EmptySessionSource())
        store.sessions = sessions
        store.lastUpdated = lastUpdated
        store.hasLoadedOnce = true
        store.previousStates = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.state) })
        return store
    }

    func start(onTransitions: (([AgentSession]) -> Void)? = nil) {
        self.onTransitions = onTransitions
        guard observers.isEmpty else {
            Task { await refresh() }
            return
        }

        Task { await refresh() }
        rescheduleTimer()

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AppSettings.didChangeNotification,
            object: AppSettings.shared,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rescheduleTimer()
                Task { await self?.refresh(force: true) }
            }
        })

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            observers.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pauseForSleep() }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resumeFromSleep() }
            })
        }
    }

    var activeSessions: [AgentSession] {
        sessions.filter { $0.state == .working || $0.state == .waitingForInput }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
    }

    var recentCompletedSessions: [AgentSession] {
        let cutoff = Date().addingTimeInterval(-recentWindow)
        return sessions
            .filter { session in
                guard session.state == .completed || session.state == .failed else { return false }
                guard let updated = session.updatedAt else { return false }
                return updated >= cutoff
            }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
            .prefix(recentCap)
            .map { $0 }
    }

    var hasWorkingSessions: Bool {
        sessions.contains { $0.state == .working }
    }

    func activeCount(for providerID: String) -> Int {
        activeSessions.filter { $0.providerID == providerID }.count
    }

    func refresh(force: Bool = false) async {
        guard !isRefreshing else { return }
        guard AppSettings.shared.sessionMonitoringEnabled else {
            if !sessions.isEmpty || isUnavailable {
                sessions = []
                isUnavailable = false
                previousStates = [:]
                hasLoadedOnce = false
                notifyChanged()
            }
            rescheduleTimer()
            return
        }

        isRefreshing = true
        notifyChanged()
        defer {
            isRefreshing = false
            notifyChanged()
            rescheduleTimer()
        }

        do {
            let fetched = try await source.fetchSessions()
            apply(fetched)
            isUnavailable = false
            lastUpdated = Date()
        } catch {
            // T3 closed / CLI missing → empty, quiet.
            apply([])
            isUnavailable = true
            lastUpdated = Date()
        }
    }

    /// Applies a new session snapshot and returns sessions that transitioned into attention/terminal states.
    @discardableResult
    func apply(_ fetched: [AgentSession]) -> [AgentSession] {
        let nextStates = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0.state) })
        var transitioned: [AgentSession] = []

        if hasLoadedOnce {
            for session in fetched {
                let previous = previousStates[session.id]
                if let previous, Self.isNotifiableTransition(from: previous, to: session.state) {
                    transitioned.append(session)
                }
            }
        }

        sessions = fetched
        previousStates = nextStates
        hasLoadedOnce = true

        if !transitioned.isEmpty {
            onTransitions?(transitioned)
            NotificationCenter.default.post(
                name: Self.sessionsTransitionedNotification,
                object: self,
                userInfo: ["sessions": transitioned]
            )
        }
        notifyChanged()
        return transitioned
    }

    static func isNotifiableTransition(from previous: AgentSessionState, to next: AgentSessionState) -> Bool {
        guard previous == .working else { return false }
        switch next {
        case .waitingForInput, .completed, .failed:
            return true
        case .working, .unknown:
            return false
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
        rescheduleTimer()
        Task { await refresh() }
    }

    private func rescheduleTimer() {
        timer?.cancel()
        timer = nil
        guard !isPausedForSleep else { return }
        guard AppSettings.shared.sessionMonitoringEnabled else { return }

        let interval = preferredInterval
        let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        let leeway = max(1, Int(interval * 0.20))
        source.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(leeway))
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                await self?.refresh()
            }
        }
        source.resume()
        timer = source
    }

    private var preferredInterval: TimeInterval {
        if isPopoverOpen { return fastInterval }
        if sessions.contains(where: { $0.state == .working || $0.state == .waitingForInput }) {
            return fastInterval
        }
        return relaxedInterval
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

private struct EmptySessionSource: SessionSource {
    func fetchSessions() async throws -> [AgentSession] { [] }
}
