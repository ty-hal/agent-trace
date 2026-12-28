import AppKit
import Foundation

@MainActor
final class SessionStore {
    static let shared = SessionStore(secondarySource: T3CodeSessionSource.secondary)

    static let didChangeNotification = Notification.Name("AgentTraceSessionStoreDidChange")

    /// Fired with `[AgentSession]` userInfo key `"sessions"` for real state transitions only.
    static let sessionsTransitionedNotification = Notification.Name("AgentTraceSessionsTransitioned")

    private(set) var sessions: [AgentSession] = []
    private(set) var lastUpdated: Date?
    private(set) var isRefreshing = false
    private(set) var isUnavailable = false
    private(set) var unavailableSources = Set<String>()
    private var lastGood = [String: SessionSnapshot]()

    /// When true, poll on the fast cadence even if no sessions are active.
    var isPopoverOpen = false {
        didSet {
            guard isPopoverOpen != oldValue else { return }
            rescheduleTimer()
        }
    }

    private struct SessionFingerprint: Equatable {
        let state: AgentSessionState
        let latestRunID: String?
    }

    private let source: any SessionSource
    private let secondarySource: (any SessionSource)?
    private var timer: DispatchSourceTimer?
    private var scheduledInterval: TimeInterval?
    private var isPausedForSleep = false
    private var observers: [NSObjectProtocol] = []
    private var previousSnapshots: [String: SessionFingerprint] = [:]
    private var pendingCompletions: [String: SessionFingerprint] = [:]
    private var hasLoadedOnce = false
    private var onTransitions: (([AgentSession]) -> Void)?

    private let fastInterval: TimeInterval = 5
    private let relaxedInterval: TimeInterval = 15
    private let recentWindow: TimeInterval = 15 * 60
    private let recentCap = 5

    init(source: any SessionSource = T3CodeSessionSource(), secondarySource: (any SessionSource)? = nil) {
        self.source = source
        self.secondarySource = secondarySource
    }

    static func preview(sessions: [AgentSession], lastUpdated: Date = Date()) -> SessionStore {
        let store = SessionStore(source: EmptySessionSource())
        store.sessions = sessions
        store.lastUpdated = lastUpdated
        store.hasLoadedOnce = true
        store.previousSnapshots = Dictionary(uniqueKeysWithValues: sessions.map {
            ($0.sessionKey, SessionFingerprint(state: $0.state, latestRunID: $0.latestRunID))
        })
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
            forName: AppSettings.sessionMonitoringChangedNotification,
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
                guard session.state == .completed || session.state == .failed || session.state == .interrupted else { return false }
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
                previousSnapshots = [:]
                pendingCompletions = [:]
                hasLoadedOnce = false
                notifyChanged()
            }
            rescheduleTimer()
            return
        }

        isRefreshing = true
        defer {
            isRefreshing = false
            rescheduleTimer()
        }

        let previousHealth = unavailableSources
        var failed = Set<String>()
        var fetched = [AgentSession]()
        var failedProjects = Set<String>()
        for (name, candidate) in [("Primary", source), ("Secondary", secondarySource)] {
            guard let candidate else { continue }
            if let snapshot = try? await candidate.fetchSnapshot(), !snapshot.unavailable {
                lastGood[name] = snapshot
                fetched += snapshot.sessions
                failedProjects.formUnion(snapshot.failedProjectIDs)
                lastUpdated = Date()
            } else {
                if name == "Primary" || lastGood[name] != nil { failed.insert(name) }
                fetched += (lastGood[name]?.sessions ?? []).map {
                    var stale = $0
                    stale.isStale = true
                    return stale
                }
            }
        }
        unavailableSources = failed
        isUnavailable = !failed.isEmpty
        let changed = applyAndReportChange(fetched, failedProjectIDs: failedProjects)
        if !changed && previousHealth != failed { notifyChanged() }
    }

    /// Applies a new session snapshot and returns sessions that transitioned into attention/terminal states.
    @discardableResult
    func apply(_ fetched: [AgentSession], failedProjectIDs: Set<String> = []) -> [AgentSession] {
        applyInternal(fetched, failedProjectIDs: failedProjectIDs).transitioned
    }

    private func applyAndReportChange(_ fetched: [AgentSession], failedProjectIDs: Set<String> = []) -> Bool {
        applyInternal(fetched, failedProjectIDs: failedProjectIDs).changed
    }

    private func applyInternal(
        _ fetched: [AgentSession],
        failedProjectIDs: Set<String>
    ) -> (transitioned: [AgentSession], changed: Bool) {
        let retained = failedProjectIDs.isEmpty
            ? []
            : sessions.filter { failedProjectIDs.contains($0.projectID) }
        let merged = (fetched + retained).sorted {
            ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast)
        }

        let nextSnapshots = Dictionary(
            merged.map { ($0.sessionKey, SessionFingerprint(state: $0.state, latestRunID: $0.latestRunID)) },
            uniquingKeysWith: { first, _ in first }
        )
        var transitioned: [AgentSession] = []
        var nextPendingCompletions: [String: SessionFingerprint] = [:]

        if hasLoadedOnce {
            for session in fetched where !session.isStale {
                guard let previous = previousSnapshots[session.sessionKey] else { continue }
                let stateChanged = Self.isNotifiableTransition(from: previous.state, to: session.state)
                let newRunFinished: Bool = {
                    guard let newRun = session.latestRunID, newRun != previous.latestRunID else { return false }
                    return session.state == .completed || session.state == .failed || session.state == .waitingForInput
                }()
                if session.state == .completed, let fingerprint = nextSnapshots[session.sessionKey] {
                    // Require another successful poll of the same completed run before alerting.
                    if pendingCompletions[session.sessionKey] == fingerprint {
                        transitioned.append(session)
                    } else if stateChanged || newRunFinished {
                        nextPendingCompletions[session.sessionKey] = fingerprint
                    }
                } else if stateChanged || newRunFinished {
                    transitioned.append(session)
                }
            }
        }

        for stale in fetched where stale.isStale {
            nextPendingCompletions[stale.sessionKey] = pendingCompletions[stale.sessionKey]
        }
        let changed = (sessions != merged) || !hasLoadedOnce
        sessions = merged
        // A failed project read cannot confirm or cancel a pending completion.
        for session in retained where nextPendingCompletions[session.sessionKey] == nil {
            nextPendingCompletions[session.sessionKey] = pendingCompletions[session.sessionKey]
        }
        pendingCompletions = nextPendingCompletions
        previousSnapshots = nextSnapshots
        hasLoadedOnce = true

        if !transitioned.isEmpty {
            onTransitions?(transitioned)
            NotificationCenter.default.post(
                name: Self.sessionsTransitionedNotification,
                object: self,
                userInfo: ["sessions": transitioned]
            )
        }
        if changed {
            notifyChanged()
        }
        return (transitioned, changed)
    }

    static func isNotifiableTransition(from previous: AgentSessionState, to next: AgentSessionState) -> Bool {
        if previous == .waitingForInput { return next == .completed || next == .failed }
        guard previous == .working else { return false }
        switch next {
        case .waitingForInput, .completed, .failed:
            return true
        case .working, .interrupted, .unknown:
            return false
        }
    }

    private func pauseForSleep() {
        guard !isPausedForSleep else { return }
        isPausedForSleep = true
        timer?.cancel()
        timer = nil
        scheduledInterval = nil
    }

    private func resumeFromSleep() {
        guard isPausedForSleep else { return }
        isPausedForSleep = false
        rescheduleTimer()
        Task { await refresh() }
    }

    private func rescheduleTimer() {
        guard !isPausedForSleep, AppSettings.shared.sessionMonitoringEnabled else {
            timer?.cancel()
            timer = nil
            scheduledInterval = nil
            return
        }

        let interval = preferredInterval
        if timer != nil, scheduledInterval == interval {
            return
        }
        timer?.cancel()
        timer = nil
        scheduledInterval = interval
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
        if isPopoverOpen || !pendingCompletions.isEmpty { return fastInterval }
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
