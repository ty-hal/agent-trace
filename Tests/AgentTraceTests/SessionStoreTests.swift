import Foundation
import Testing
@testable import AgentTrace

@MainActor
struct SessionStoreTests {
    @Test func identicalThreadIDsHaveIndependentTransitions() {
        var a = sample(id: "same", state: .working, provider: "codex", latestRunID: "r")
        var b = a
        a.environmentID = "primary"
        b.environmentID = "secondary"
        let store = SessionStore.preview(sessions: [a, b])
        b = sample(id: "same", state: .completed, provider: "codex", latestRunID: "r")
        b.environmentID = "secondary"
        #expect(store.apply([a, b]).isEmpty)
        b.isStale = true
        #expect(store.apply([a, b]).isEmpty)
        b.isStale = false
        #expect(store.apply([a, b]).map(\.environmentID) == ["secondary"])
    }

    @Test func testInitialLoadDoesNotEmitTransitions() {
        let store = SessionStore.preview(sessions: [])
        let working = sample(id: "a", state: .working, provider: "codex")
        let transitioned = store.apply([working])
        #expect(transitioned.isEmpty)
        #expect(store.activeSessions.count == 1)
        #expect(store.activeCount(for: "codex") == 1)
        #expect(store.hasWorkingSessions)
    }

    @Test func testNotifiesOnlyWorkingToTerminalOrWaiting() {
        let store = SessionStore.preview(sessions: [
            sample(id: "a", state: .working, provider: "codex"),
            sample(id: "b", state: .working, provider: "antigravity"),
        ])

        let next = [
            sample(id: "a", state: .completed, provider: "codex"),
            sample(id: "b", state: .waitingForInput, provider: "antigravity"),
            sample(id: "c", state: .working, provider: "codex"),
        ]
        let transitioned = store.apply(next)
        #expect(transitioned.map(\.id) == ["b"])
        #expect(store.apply(next).map(\.id) == ["a"])
        #expect(store.activeCount(for: "codex") == 1)
        #expect(store.activeCount(for: "antigravity") == 1)
        #expect(store.hasWorkingSessions)
    }

    @Test func testDoesNotNotifyWorkingToWorkingOrUnknown() {
        #expect(SessionStore.isNotifiableTransition(from: .working, to: .working) == false)
        #expect(SessionStore.isNotifiableTransition(from: .working, to: .unknown) == false)
        #expect(SessionStore.isNotifiableTransition(from: .working, to: .interrupted) == false)
        #expect(SessionStore.isNotifiableTransition(from: .waitingForInput, to: .completed) == true)
        #expect(SessionStore.isNotifiableTransition(from: .completed, to: .failed) == false)
        #expect(SessionStore.isNotifiableTransition(from: .working, to: .failed) == true)
    }

    @Test func testRepeatedTurnWithNewRunIdNotifiesOnce() {
        let store = SessionStore.preview(sessions: [
            sample(id: "a", state: .completed, provider: "codex", latestRunID: "run-1"),
        ])

        let sameRun = store.apply([
            sample(id: "a", state: .completed, provider: "codex", latestRunID: "run-1"),
        ])
        #expect(sameRun.isEmpty)

        let nextRun = store.apply([
            sample(id: "a", state: .completed, provider: "codex", latestRunID: "run-2"),
        ])
        #expect(nextRun.isEmpty)

        let repeatedPoll = store.apply([
            sample(id: "a", state: .completed, provider: "codex", latestRunID: "run-2"),
        ])
        #expect(repeatedPoll.map(\.id) == ["a"])
        #expect(store.apply([
            sample(id: "a", state: .completed, provider: "codex", latestRunID: "run-2"),
        ]).isEmpty)
    }

    @Test func testContinuationCancelsPendingCompletion() {
        let running = sample(id: "a", state: .working, provider: "codex", latestRunID: "run-1")
        let completed = sample(id: "a", state: .completed, provider: "codex", latestRunID: "run-1")
        let continued = sample(id: "a", state: .working, provider: "codex", latestRunID: "run-2")
        let store = SessionStore.preview(sessions: [running])

        #expect(store.apply([completed]).isEmpty)
        #expect(store.apply([continued]).isEmpty)
    }

    @Test func testPartialProjectFailurePreservesStateForNextTransition() {
        let store = SessionStore.preview(sessions: [
            sample(id: "a", state: .working, provider: "codex", projectID: "proj-1", latestRunID: "run-1"),
            sample(id: "b", state: .working, provider: "antigravity", projectID: "proj-2", latestRunID: "run-2"),
        ])

        // proj-1 fails to fetch this poll; proj-2 succeeds.
        let duringFailure = store.apply(
            [sample(id: "b", state: .working, provider: "antigravity", projectID: "proj-2", latestRunID: "run-2")],
            failedProjectIDs: ["proj-1"]
        )
        #expect(duringFailure.isEmpty)
        #expect(store.sessions.count == 2)

        // Next poll succeeds for proj-1 and session "a" completed during the outage.
        let recovered = store.apply([
            sample(id: "a", state: .completed, provider: "codex", projectID: "proj-1", latestRunID: "run-1"),
            sample(id: "b", state: .working, provider: "antigravity", projectID: "proj-2", latestRunID: "run-2"),
        ])
        #expect(recovered.isEmpty)
        #expect(store.apply([
            sample(id: "a", state: .completed, provider: "codex", projectID: "proj-1", latestRunID: "run-1"),
        ]).map(\.id) == ["a"])
    }

    @Test func testDismissAndRestorePersistsInAppSettings() {
        let settings = AppSettings.shared
        let previous = settings.dismissedSessionIDs
        defer { settings.dismissedSessionIDs = previous }

        settings.dismissedSessionIDs = []
        #expect(settings.isSessionDismissed("sess-1") == false)

        settings.dismissSession("sess-1")
        #expect(settings.isSessionDismissed("sess-1") == true)
        let stored = UserDefaults.standard.array(forKey: "dismissedSessionIDs") as? [String] ?? []
        #expect(stored.contains("sess-1"))

        settings.restoreDismissedSessions()
        #expect(settings.isSessionDismissed("sess-1") == false)
    }

    @Test func testRecentCompletedIsCappedAndWindowed() {
        let now = Date()
        let store = SessionStore.preview(sessions: [
            sample(id: "old", state: .completed, provider: "codex", updatedAt: now.addingTimeInterval(-40 * 60)),
            sample(id: "r1", state: .completed, provider: "codex", updatedAt: now.addingTimeInterval(-2 * 60)),
            sample(id: "r2", state: .failed, provider: "antigravity", updatedAt: now.addingTimeInterval(-4 * 60)),
            sample(id: "r3", state: .completed, provider: "codex", updatedAt: now.addingTimeInterval(-6 * 60)),
            sample(id: "r4", state: .completed, provider: "codex", updatedAt: now.addingTimeInterval(-8 * 60)),
            sample(id: "r5", state: .completed, provider: "codex", updatedAt: now.addingTimeInterval(-10 * 60)),
            sample(id: "r6", state: .completed, provider: "codex", updatedAt: now.addingTimeInterval(-12 * 60)),
        ])
        let recent = store.recentCompletedSessions
        #expect(recent.count == 5)
        #expect(recent.map(\.id).contains("old") == false)
        #expect(recent.first?.id == "r1")
    }

    @Test func childCompletionIsAuditedButOnlyParentCompletionNotifies() {
        let parent = sample(id: "parent", state: .working, provider: "codex")
        let child = sample(id: "child", state: .working, provider: "codex", isSubagent: true)
        let store = SessionStore.preview(sessions: [parent, child])
        let done = sample(id: "child", state: .completed, provider: "codex", isSubagent: true)
        #expect(store.apply([parent, done]).isEmpty)
        let transitions = store.apply([parent, done])
        #expect(transitions.map(\.id) == ["child"])
        #expect(transitions.filter(SessionNotifier.shouldNotify).isEmpty)
        let finished = sample(id: "parent", state: .completed, provider: "codex")
        #expect(store.apply([finished, done]).isEmpty)
        #expect(store.apply([finished, done]).filter(SessionNotifier.shouldNotify).map(\.id) == ["parent"])
        #expect(store.apply([finished, done]).isEmpty)
        for state in [AgentSessionState.failed, .waitingForInput] {
            #expect(SessionNotifier.shouldNotify(sample(id: "child", state: state, provider: "codex", isSubagent: true)))
        }
    }

    @Test func accountDisplayRespectsSelectionVisibilityAndDuplicateLogins() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let accounts = try ["codex", "codex-secondary"].map { id in
            let home = root.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            return CodexProvider(id: id, homeDirectory: home)
        }
        func display(_ visible: [CodexProvider], all: Bool) -> CodexAccountSelection.Display {
            .init(visible: visible, showAll: all, override: "codex-secondary", sessions: [])
        }
        #expect(display(accounts, all: false).shown.map(\.id) == ["codex-secondary"])
        #expect(display(accounts, all: true).shown.map(\.id) == ["codex", "codex-secondary"])
        #expect(display([accounts[0]], all: true).shown.map(\.id) == ["codex"])
        for account in accounts {
            try Data(#"{"tokens":{"account_id":"same"}}"#.utf8).write(to: CodexAuth.authURL(in: account.homeDirectory))
        }
        #expect(display(accounts, all: true).choices.map(\.id) == ["codex"])
    }

    private func sample(
        id: String,
        state: AgentSessionState,
        provider: String,
        projectID: String = "p",
        updatedAt: Date = Date(),
        latestRunID: String? = nil,
        isSubagent: Bool = false
    ) -> AgentSession {
        AgentSession(
            id: id,
            providerID: provider,
            model: nil,
            projectID: projectID,
            projectName: "project",
            title: "Session \(id)",
            state: state,
            startedAt: updatedAt.addingTimeInterval(-60),
            updatedAt: updatedAt,
            openURL: nil,
            isSubagent: isSubagent,
            latestRunID: latestRunID
        )
    }
}
