import AppKit

@MainActor
final class SessionListView: NSView {
    private let onSelect: (AgentSession) -> Void

    init(sessions: [AgentSession], onSelect: @escaping (AgentSession) -> Void) {
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let heading = NSTextField(labelWithString: "Sessions")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.textColor = .labelColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(heading)

        if sessions.isEmpty {
            let empty = NSTextField(labelWithString: "No active sessions")
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = .secondaryLabelColor
            stack.addArrangedSubview(empty)
        } else {
            for session in sessions {
                let row = SessionRowView(session: session) { [weak self] selected in
                    self?.onSelect(selected)
                }
                stack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
private final class SessionRowView: NSView {
    private let session: AgentSession
    private let onSelect: (AgentSession) -> Void

    init(session: AgentSession, onSelect: @escaping (AgentSession) -> Void) {
        self.session = session
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let logo = NSImageView(image: Logo.nsImage(session.providerID, pointSize: 13))
        logo.contentTintColor = .labelColor
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 13),
            logo.heightAnchor.constraint(equalToConstant: 13),
        ])

        let title = NSTextField(labelWithString: session.title)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var metaParts: [String] = []
        if let project = session.projectName.nonBlank { metaParts.append(project) }
        if let elapsed = Self.elapsedLabel(for: session) { metaParts.append(elapsed) }
        let meta = NSTextField(labelWithString: metaParts.joined(separator: " · "))
        meta.font = .systemFont(ofSize: 11)
        meta.textColor = .secondaryLabelColor
        meta.lineBreakMode = .byTruncatingTail
        meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [title, meta])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setHuggingPriority(.defaultLow, for: .horizontal)

        let badge = Self.makeBadge(for: session.state)
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [logo, textStack, badge])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.distribution = .fill
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick))
        addGestureRecognizer(click)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    @objc private func handleClick() {
        onSelect(session)
    }

    private static func makeBadge(for state: AgentSessionState) -> NSView {
        let label: String
        let color: NSColor
        switch state {
        case .working:
            label = "Working"
            color = .systemBlue
        case .waitingForInput:
            label = "Needs input"
            color = .systemOrange
        case .completed:
            label = "Done"
            color = .secondaryLabelColor
        case .failed:
            label = "Failed"
            color = .systemRed
        case .unknown:
            label = "…"
            color = .tertiaryLabelColor
        }

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = color.cgColor
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
        ])

        let text = NSTextField(labelWithString: label)
        text.font = .systemFont(ofSize: 10, weight: .medium)
        text.textColor = color
        text.setContentHuggingPriority(.required, for: .horizontal)

        let badge = NSStackView(views: [dot, text])
        badge.orientation = .horizontal
        badge.alignment = .centerY
        badge.spacing = 4
        badge.setContentHuggingPriority(.required, for: .horizontal)
        return badge
    }

    private static func elapsedLabel(for session: AgentSession) -> String? {
        let date = session.updatedAt ?? session.startedAt
        guard let date else { return nil }
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return "\(max(seconds, 1))s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 48 { return "\(hours)h" }
        return "\(hours / 24)d"
    }
}
