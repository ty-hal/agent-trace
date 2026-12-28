import AppKit

@MainActor
final class RecoveryButton: NSButton {
    private let session: AgentSession

    init(session: AgentSession) {
        self.session = session
        super.init(frame: .zero)
        title = "Review recovery · " + session.title
        toolTip = title
        bezelStyle = .rounded
        lineBreakMode = .byTruncatingTail
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        target = self
        action = #selector(review)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    @objc private func review() {
        guard let run = session.latestRunID else { return }
        let provider = session.providerID, thread = session.id
        isEnabled = false
        Task {
            defer { isEnabled = true }
            do {
                let preview = try await Task.detached(priority: .userInitiated) {
                    try RecoveryPreview.prepare(provider: provider, thread: thread, run: run)
                }.value
                let alert = NSAlert()
                alert.messageText = "Continue on \(preview.destination)?"
                alert.informativeText = "Review what the other account will receive. Verify its tools and remove private information. This uses the same working folder and pauses pending source messages."
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 260))
                scroll.hasVerticalScroller = true
                let editor = NSTextView(frame: scroll.bounds)
                editor.isRichText = false
                editor.isVerticallyResizable = true
                editor.textContainer?.widthTracksTextView = true
                editor.string = preview.brief
                scroll.documentView = editor
                let servers = NSTextField()
                servers.placeholderString = "Required MCP server names, comma separated (optional)"
                let stack = NSStackView(views: [scroll, servers])
                stack.orientation = .vertical
                stack.frame = NSRect(x: 0, y: 0, width: 480, height: 300)
                scroll.widthAnchor.constraint(equalToConstant: 480).isActive = true
                scroll.heightAnchor.constraint(equalToConstant: 260).isActive = true
                servers.widthAnchor.constraint(equalToConstant: 480).isActive = true
                alert.accessoryView = stack
                alert.addButton(withTitle: "Schedule continuation")
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Copy brief")
                while true {
                    switch alert.runModal() {
                    case .alertFirstButtonReturn:
                        do {
                            let required = servers.stringValue.split(separator: ",").compactMap { String($0).nonBlank }
                            let prompt = editor.string
                            let item = try await Task.detached(priority: .userInitiated) {
                                try preview.reviewedItem(prompt, requiredServers: required)
                            }.value
                            try ContinuationStore.shared.saveRecovery(item)
                            return
                        } catch { alert.informativeText = error.localizedDescription }
                    case .alertThirdButtonReturn:
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(editor.string, forType: .string)
                        return
                    default: return
                    }
                }
            } catch { NSAlert(error: error).runModal() }
        }
    }
}
