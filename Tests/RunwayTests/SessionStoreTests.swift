import Foundation
import Testing
@testable import Runway

@MainActor
struct SessionStoreTests {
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
        #expect(Set(transitioned.map(\.id)) == Set(["a", "b"]))
        #expect(store.activeCount(for: "codex") == 1)
        #expect(store.activeCount(for: "antigravity") == 1)
        #expect(store.hasWorkingSessions)
    }

    @Test func testDoesNotNotifyWorkingToWorkingOrUnknown() {
        #expect(SessionStore.isNotifiableTransition(from: .working, to: .working) == false)
        #expect(SessionStore.isNotifiableTransition(from: .working, to: .unknown) == false)
        #expect(SessionStore.isNotifiableTransition(from: .waitingForInput, to: .completed) == false)
        #expect(SessionStore.isNotifiableTransition(from: .completed, to: .failed) == false)
        #expect(SessionStore.isNotifiableTransition(from: .working, to: .failed) == true)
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

    private func sample(
        id: String,
        state: AgentSessionState,
        provider: String,
        updatedAt: Date = Date()
    ) -> AgentSession {
        AgentSession(
            id: id,
            providerID: provider,
            model: nil,
            projectID: "p",
            projectName: "project",
            title: "Session \(id)",
            state: state,
            startedAt: updatedAt.addingTimeInterval(-60),
            updatedAt: updatedAt,
            openURL: nil,
            isSubagent: false
        )
    }
}
