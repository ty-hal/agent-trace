import AppKit

enum SessionContinuationUIState: Equatable {
    case scheduled(Date)
    case canSchedule(Date)
}

@MainActor
final class SessionListView: NSView {
    private let onSelect: (AgentSession) -> Void
    private let onDismiss: ((AgentSession) -> Void)?
    private let onRestoreHidden: (() -> Void)?
    private let onToggleContinuation: ((AgentSession) -> Void)?

    init(
        sessions: [AgentSession],
        hiddenCount: Int = 0,
        continuationState: ((AgentSession) -> SessionContinuationUIState?)? = nil,
        onSelect: @escaping (AgentSession) -> Void,
        onDismiss: ((AgentSession) -> Void)? = nil,
        onRestoreHidden: (() -> Void)? = nil,
        onToggleContinuation: ((AgentSession) -> Void)? = nil
    ) {
        self.onSelect = onSelect
        self.onDismiss = onDismiss
        self.onRestoreHidden = onRestoreHidden
        self.onToggleContinuation = onToggleContinuation
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let heading = NSTextField(labelWithString: "Sessions")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.textColor = .labelColor

        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addArrangedSubview(heading)

        if hiddenCount > 0, onRestoreHidden != nil {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let restoreButton = PointerButton(
                title: "Show \(hiddenCount) hidden",
                target: self,
                action: #selector(handleRestoreHidden)
            )
            restoreButton.isBordered = false
            restoreButton.font = .systemFont(ofSize: 11)
            restoreButton.contentTintColor = .secondaryLabelColor
            restoreButton.toolTip = "Restore hidden sessions"
            headerRow.addArrangedSubview(spacer)
            headerRow.addArrangedSubview(restoreButton)
        }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if sessions.isEmpty {
            let emptyText = hiddenCount > 0 ? "All sessions hidden" : "No active sessions"
            let empty = NSTextField(labelWithString: emptyText)
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = .secondaryLabelColor
            stack.addArrangedSubview(empty)
        } else {
            for session in sessions {
                let row = SessionRowView(
                    session: session,
                    continuationUI: continuationState?(session),
                    onSelect: { [weak self] selected in
                        self?.onSelect(selected)
                    },
                    onDismiss: onDismiss == nil ? nil : { [weak self] dismissed in
                        self?.onDismiss?(dismissed)
                    },
                    onToggleContinuation: onToggleContinuation == nil ? nil : { [weak self] toggled in
                        self?.onToggleContinuation?(toggled)
                    }
                )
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

    @objc private func handleRestoreHidden() {
        onRestoreHidden?()
    }
}

@MainActor
private final class SessionRowView: NSView {
    private let session: AgentSession
    private let onSelect: (AgentSession) -> Void
    private let onDismiss: ((AgentSession) -> Void)?
    private let onToggleContinuation: ((AgentSession) -> Void)?
    private let badge: NSView
    private let dismissButton: PointerButton?
    private let continuationButton: PointerButton?
    private var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            updateHoverState()
        }
    }

    init(
        session: AgentSession,
        continuationUI: SessionContinuationUIState? = nil,
        onSelect: @escaping (AgentSession) -> Void,
        onDismiss: ((AgentSession) -> Void)?,
        onToggleContinuation: ((AgentSession) -> Void)? = nil
    ) {
        self.session = session
        self.onSelect = onSelect
        self.onDismiss = onDismiss
        self.onToggleContinuation = onToggleContinuation
        self.badge = Self.makeBadge(for: session.state)

        if let continuationUI, onToggleContinuation != nil {
            let button = PointerButton()
            button.title = ""
            button.isBordered = false
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            let symbolName: String
            switch continuationUI {
            case .scheduled:
                symbolName = "clock.fill"
                button.contentTintColor = .controlAccentColor
                button.toolTip = "Scheduled to resume at reset — click to cancel"
            case .canSchedule:
                symbolName = "calendar.badge.plus"
                button.contentTintColor = .secondaryLabelColor
                button.toolTip = "Schedule continuation when usage resets"
            }
            button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: button.toolTip)?
                .withSymbolConfiguration(config)
            button.translatesAutoresizingMaskIntoConstraints = false
            self.continuationButton = button
        } else {
            self.continuationButton = nil
        }

        if onDismiss != nil {
            let button = PointerButton()
            button.isBordered = false
            let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            button.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Hide session")?
                .withSymbolConfiguration(config)
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = "Hide session"
            button.translatesAutoresizingMaskIntoConstraints = false
            button.isHidden = true
            self.dismissButton = button
        } else {
            self.dismissButton = nil
        }

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6

        if let dismissButton {
            dismissButton.target = self
            dismissButton.action = #selector(handleDismiss)
        }
        if let continuationButton {
            continuationButton.target = self
            continuationButton.action = #selector(handleToggleContinuation)
        }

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
        title.maximumNumberOfLines = 1
        title.usesSingleLineMode = true
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var metaParts: [String] = []
        if let project = session.projectName.nonBlank { metaParts.append(project) }
        if let elapsed = Self.elapsedLabel(for: session) { metaParts.append(elapsed) }
        if let context = session.contextUsage?.compactLabel { metaParts.append(context) }
        let meta = NSTextField(labelWithString: metaParts.joined(separator: " · "))
        meta.font = .systemFont(ofSize: 11)
        meta.textColor = .secondaryLabelColor
        meta.lineBreakMode = .byTruncatingTail
        meta.maximumNumberOfLines = 1
        meta.usesSingleLineMode = true
        meta.setContentHuggingPriority(.defaultLow, for: .horizontal)
        meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [title, meta])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(logo)
        addSubview(textStack)
        addSubview(badge)
        if let continuationButton {
            addSubview(continuationButton)
        }
        if let dismissButton {
            addSubview(dismissButton)
        }

        let trailingLimitAnchor = continuationButton?.leadingAnchor ?? badge.leadingAnchor
        var constraints: [NSLayoutConstraint] = [
            heightAnchor.constraint(greaterThanOrEqualToConstant: 34),

            logo.leadingAnchor.constraint(equalTo: leadingAnchor),
            logo.centerYAnchor.constraint(equalTo: centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: logo.trailingAnchor, constant: 8),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingLimitAnchor, constant: -8),

            badge.trailingAnchor.constraint(equalTo: trailingAnchor),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ]

        if let continuationButton {
            constraints.append(contentsOf: [
                continuationButton.trailingAnchor.constraint(equalTo: badge.leadingAnchor, constant: -6),
                continuationButton.centerYAnchor.constraint(equalTo: centerYAnchor),
                continuationButton.widthAnchor.constraint(equalToConstant: 20),
                continuationButton.heightAnchor.constraint(equalToConstant: 20),
            ])
        }

        if let dismissButton {
            constraints.append(contentsOf: [
                dismissButton.trailingAnchor.constraint(equalTo: trailingAnchor),
                dismissButton.centerYAnchor.constraint(equalTo: centerYAnchor),
                dismissButton.widthAnchor.constraint(equalToConstant: 20),
                dismissButton.heightAnchor.constraint(equalToConstant: 20),
            ])
        }

        NSLayoutConstraint.activate(constraints)

        let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick(_:)))
        addGestureRecognizer(click)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func updateHoverState() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isHovered
                ? NSColor.labelColor.withAlphaComponent(0.07).cgColor
                : NSColor.clear.cgColor
        }
        if let dismissButton {
            dismissButton.isHidden = !isHovered
            badge.isHidden = isHovered
        }
    }

    @objc private func handleClick(_ recognizer: NSClickGestureRecognizer) {
        if let dismissButton, !dismissButton.isHidden {
            let pointInButton = recognizer.location(in: dismissButton)
            if dismissButton.bounds.contains(pointInButton) {
                return
            }
        }
        if let continuationButton, !continuationButton.isHidden {
            let pointInButton = recognizer.location(in: continuationButton)
            if continuationButton.bounds.contains(pointInButton) {
                return
            }
        }
        onSelect(session)
    }

    @objc private func handleDismiss() {
        onDismiss?(session)
    }

    @objc private func handleToggleContinuation() {
        onToggleContinuation?(session)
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
        case .interrupted:
            label = "Stopped"
            color = .secondaryLabelColor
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
