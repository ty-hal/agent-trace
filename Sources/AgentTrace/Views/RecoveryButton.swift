import AppKit

@MainActor
final class RecoveryButton: NSButton {
    private static var moving = Set<String>()
    private let session: AgentSession

    init(session: AgentSession) {
        self.session = session
        super.init(frame: .zero)
        title = "Move to " + (session.providerID == CodexAccountSelection.secondaryID ? "Ty’s MacBook" : "Codex Secondary") + " · " + session.title
        toolTip = title
        bezelStyle = .rounded
        lineBreakMode = .byTruncatingTail
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        target = self
        action = #selector(move)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    @objc private func move() {
        guard Self.moving.insert(session.sessionKey).inserted else { return }
        isEnabled = false
        Task {
            defer { Self.moving.remove(session.sessionKey) }
            do {
                let url = try await T3ThreadHandoff.move(provider: session.providerID, thread: session.id)
                T3CodeApp.open(url)
            } catch {
                isEnabled = true
                NSAlert(error: error).runModal()
            }
        }
    }
}
