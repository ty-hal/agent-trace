import AppKit

final class ProviderCardView: NSView {
    struct Section {
        let provider: any UsageProvider
        let state: ProviderState
        var email: String?
        var pending: [ScheduledContinuation] = []

        var title: String {
            guard let email else { return provider.displayName }
            return "\(provider.displayName) · \(email)"
        }
    }

    private let sections: [Section]
    private let accountChoices: [CodexProvider]
    private let onSelectAccount: (String?) -> Void
    private let onScheduleResume: (any UsageProvider) -> Void
    private let onEditResume: (ScheduledContinuation) -> Void
    private let onCancelResume: (UUID) -> Void

    init(
        sections: [Section],
        showResetCountdown: Bool,
        accounts: [CodexProvider],
        onSelectAccount: @escaping (String?) -> Void,
        onScheduleResume: @escaping (any UsageProvider) -> Void,
        onEditResume: @escaping (ScheduledContinuation) -> Void = { _ in },
        onCancelResume: @escaping (UUID) -> Void
    ) {
        self.sections = sections
        accountChoices = accounts
        self.onSelectAccount = onSelectAccount
        self.onScheduleResume = onScheduleResume
        self.onEditResume = onEditResume
        self.onCancelResume = onCancelResume
        super.init(frame: .zero)
        let provider = sections[0].provider
        let compact = sections.count > 1
        translatesAutoresizingMaskIntoConstraints = false

        // Header row: logo + provider name + optional plan label
        let logoView = NSImageView(image: Logo.nsImage(provider.logoResource, pointSize: 14))
        logoView.contentTintColor = .labelColor
        logoView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logoView.widthAnchor.constraint(equalToConstant: 14),
            logoView.heightAnchor.constraint(equalToConstant: 14),
        ])

        let nameLabel = NSTextField(labelWithString: provider.displayName)
        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        var headerViews: [NSView] = [logoView, nameLabel, spacer]
        if accounts.count > 1 {
            let picker = PointerButton(title: provider.displayName, target: self, action: #selector(showAccountMenu(_:)))
            picker.isBordered = false
            picker.font = .systemFont(ofSize: 13, weight: .semibold)
            picker.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Choose account")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
            picker.imagePosition = .imageTrailing
            picker.contentTintColor = .labelColor
            picker.toolTip = "Choose Codex account"
            headerViews[1] = picker
        }
        if !compact, let plan = sections[0].state.displayedUsage?.planLabel {
            let planLabel = NSTextField(labelWithString: plan)
            planLabel.font = .systemFont(ofSize: 12)
            planLabel.textColor = .secondaryLabelColor
            planLabel.setContentHuggingPriority(.required, for: .horizontal)
            headerViews.append(planLabel)
        }
        if sections.contains(where: { $0.state.displayedUsage != nil }) {
            let hasPending = sections.contains { !$0.pending.isEmpty }
            let scheduleTip = hasPending ? "Add scheduled message…" : "Schedule message…"
            let scheduleButton = PointerButton(title: "", target: self, action: #selector(handleScheduleResume(_:)))
            scheduleButton.isBordered = false
            scheduleButton.image = NSImage(systemSymbolName: "calendar.badge.plus", accessibilityDescription: scheduleTip)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .medium))
            scheduleButton.contentTintColor = .secondaryLabelColor
            scheduleButton.toolTip = scheduleTip
            scheduleButton.setAccessibilityLabel(scheduleTip)
            scheduleButton.setContentHuggingPriority(.required, for: .horizontal)
            headerViews.append(scheduleButton)
        }

        let header = NSStackView(views: headerViews)
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false

        // Native NSBox card
        let box = NSBox()
        box.boxType = .primary
        box.titlePosition = .noTitle
        box.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        box.contentViewMargins = NSSize(width: 10, height: 10)
        box.translatesAutoresizingMaskIntoConstraints = false

        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        for (index, section) in sections.enumerated() {
            if compact {
                if index > 0 {
                    let divider = NSBox()
                    divider.boxType = .separator
                    content.addArrangedSubview(divider)
                }
                let name = NSTextField(labelWithString: section.title)
                name.font = .systemFont(ofSize: 12, weight: .medium)
                name.lineBreakMode = .byTruncatingMiddle
                name.toolTip = section.title
                name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                let plan = NSTextField(labelWithString: section.state.displayedUsage?.planLabel ?? "")
                plan.font = .systemFont(ofSize: 11)
                plan.textColor = .secondaryLabelColor
                plan.setContentHuggingPriority(.required, for: .horizontal)
                content.addArrangedSubview(NSStackView(views: [name, NSView(), plan]))
            }
            content.addArrangedSubview(makeContentView(
                state: section.state, showResetCountdown: showResetCountdown, compact: compact))
            for item in section.pending {
                content.addArrangedSubview(makeScheduledRow(item))
            }
        }
        for row in content.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        if let boxContent = box.contentView {
            boxContent.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: boxContent.topAnchor),
                content.leadingAnchor.constraint(equalTo: boxContent.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: boxContent.trailingAnchor),
                content.bottomAnchor.constraint(equalTo: boxContent.bottomAnchor),
            ])
        }

        let outer = NSStackView(views: [header, box])
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 6
        outer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outer)

        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: topAnchor),
            outer.leadingAnchor.constraint(equalTo: leadingAnchor),
            outer.trailingAnchor.constraint(equalTo: trailingAnchor),
            outer.bottomAnchor.constraint(equalTo: bottomAnchor),
            header.widthAnchor.constraint(equalTo: outer.widthAnchor),
            box.widthAnchor.constraint(equalTo: outer.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func handleScheduleResume(_ sender: NSButton) {
        guard sections.count > 1 else { return onScheduleResume(sections[0].provider) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for section in sections {
            let item = menu.addItem(withTitle: section.title, action: #selector(scheduleAccount(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = section.provider.id
            item.isEnabled = section.state.displayedUsage != nil
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
    }

    @objc private func scheduleAccount(_ sender: NSMenuItem) {
        guard let section = sections.first(where: { $0.provider.id == sender.representedObject as? String }) else { return }
        onScheduleResume(section.provider)
    }

    @objc private func handleEditResume(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let item = sections.lazy.flatMap(\.pending).first(where: { $0.id.uuidString == id }) else { return }
        onEditResume(item)
    }

    @objc private func handleCancelResume(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw) else { return }
        onCancelResume(id)
    }

    @objc private func showAccountMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let all = menu.addItem(withTitle: "Show all accounts", action: #selector(pickAccount(_:)), keyEquivalent: "")
        all.target = self
        all.state = sections.count > 1 ? .on : .off
        menu.addItem(.separator())
        for account in accountChoices {
            let email = account.identity?.email
            let title = email.map { "\(account.displayName) · \($0)" } ?? account.displayName
            let item = NSMenuItem(title: title, action: #selector(pickAccount(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = account.id
            item.state = sections.count == 1 && account.id == sections[0].provider.id ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
    }

    @objc private func pickAccount(_ sender: NSMenuItem) {
        guard sender.state != .on else { return }
        onSelectAccount(sender.representedObject as? String)
    }

    private func makeScheduledRow(_ item: ScheduledContinuation) -> NSView {
        let symName: String
        if item.isPaused {
            symName = "pause.circle.fill"
        } else if item.parentID != nil {
            symName = "arrow.turn.down.right"
        } else if item.repeatOnReset {
            symName = "repeat.circle.fill"
        } else {
            symName = "clock.fill"
        }
        var details = item.sessionTitle
        if case .t3NewThread = item.target,
           let firstLine = item.prompt.split(whereSeparator: \.isNewline).first {
            details = "\(firstLine) · \(details)"
        }
        switch item.trigger {
        case let .atTime(date, _):
            details += " · \(date.formatted(date: .omitted, time: .shortened))"
        case let .afterItem(_, condition, _):
            details += " · \(condition.displayName.lowercased())"
        case .onQuotaReset:
            if item.repeatOnReset {
                details += item.checkoutRunID == nil ? " · retries on limit" : " · awaiting outcome"
            }
        }
        if item.isPaused {
            details += " · Paused"
        }
        let editButton = ScheduledMessageButton(
            title: details, target: self, action: #selector(handleEditResume(_:)))
        editButton.isBordered = false
        editButton.alignment = .left
        editButton.lineBreakMode = .byTruncatingTail
        editButton.font = .systemFont(ofSize: 11)
        editButton.image = NSImage(systemSymbolName: symName, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .medium))
        editButton.imagePosition = .imageLeading
        editButton.contentTintColor = .secondaryLabelColor
        editButton.toolTip = item.checkoutIssue ?? "Edit: \(details)"
        editButton.setAccessibilityLabel("Edit scheduled message: \(details)")
        editButton.identifier = NSUserInterfaceItemIdentifier(item.id.uuidString)
        editButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        editButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let cancelButton = PointerButton()
        cancelButton.isBordered = false
        cancelButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel scheduled message")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
        cancelButton.contentTintColor = .systemRed
        cancelButton.toolTip = "Cancel scheduled message"
        cancelButton.identifier = NSUserInterfaceItemIdentifier(item.id.uuidString)
        cancelButton.target = self
        cancelButton.action = #selector(handleCancelResume(_:))
        cancelButton.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [editButton, cancelButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        if item.parentID != nil {
            row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 0)
        }
        return row
    }

    private func makeContentView(
        state: ProviderState,
        showResetCountdown: Bool,
        compact: Bool
    ) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        switch state {
        case .loading:
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            spinner.translatesAutoresizingMaskIntoConstraints = false

            let label = NSTextField(labelWithString: "Loading…")
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor

            let row = NSStackView(views: [spinner, label])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            row.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
                row.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                row.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
                row.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])

        case let .loaded(usage), let .stale(usage, _, _):
            let showResetCountdown = showResetCountdown && state == .loaded(usage)
            var barViews: [UsageBarView] = [
                UsageBarView(compact: true, grid: true, title: usage.windowLabelPrefix + "5-hour", window: usage.fiveHour, showResetCountdown: showResetCountdown),
            ]
            if let weekly = usage.weekly {
                barViews.append(UsageBarView(compact: true, grid: true, title: usage.windowLabelPrefix + "Weekly", window: weekly, showResetCountdown: showResetCountdown, resetStyle: .weekday))
            }
            for scoped in usage.modelFiveHour {
                barViews.append(UsageBarView(compact: true, grid: true, title: scoped.title, window: scoped.window, showResetCountdown: showResetCountdown))
            }
            for scoped in usage.modelWeekly {
                barViews.append(UsageBarView(compact: true, grid: true, title: scoped.title, window: scoped.window, showResetCountdown: showResetCountdown, resetStyle: .weekday))
            }
            if let monthly = usage.monthly {
                barViews.append(UsageBarView(compact: true, grid: true, title: "Monthly", window: monthly, showResetCountdown: showResetCountdown, resetStyle: .date))
            }

            var bars: [NSView] = []
            var idx = 0
            while idx < barViews.count {
                if idx + 1 < barViews.count {
                    let pair = NSStackView(views: [barViews[idx], barViews[idx + 1]])
                    pair.orientation = .horizontal
                    pair.distribution = .fillEqually
                    pair.alignment = .top
                    pair.spacing = 10
                    pair.translatesAutoresizingMaskIntoConstraints = false
                    bars.append(pair)
                    idx += 2
                } else {
                    bars.append(barViews[idx])
                    idx += 1
                }
            }

            if let resetCredits = usage.resetCredits, resetCredits.availableCount > 0 {
                let count = resetCredits.availableCount
                let noun = count == 1 ? "reset" : "resets"
                var summary = "\(count) \(noun) available"
                if !resetCredits.expirations.isEmpty {
                    let dates = resetCredits.expirations.map { expiration in
                        expiration?.formatted(date: .abbreviated, time: .shortened) ?? "no expiry"
                    }
                    summary += " · expires " + dates.joined(separator: ", ")
                }
                let label = NSTextField(wrappingLabelWithString: summary)
                label.font = .systemFont(ofSize: 11)
                label.textColor = .secondaryLabelColor
                bars.append(label)
            }

            if case let .stale(_, observedAt, message) = state {
                let age = RelativeDateTimeFormatter().localizedString(for: observedAt, relativeTo: Date())
                let label = NSTextField(wrappingLabelWithString: "Last successful reading \(age). \(message)")
                label.font = .systemFont(ofSize: 11)
                label.textColor = .secondaryLabelColor
                bars.insert(label, at: 0)
            }

            let stack = NSStackView(views: bars)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = compact ? 6 : 10
            stack.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
                stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            for bar in bars {
                bar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }

        case let .failed(message):
            let icon = NSImageView()
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            if let sym = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig) {
                icon.image = sym
            }
            icon.contentTintColor = .secondaryLabelColor
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.setContentHuggingPriority(.required, for: .horizontal)
            icon.setContentCompressionResistancePriority(.required, for: .horizontal)

            let label = NSTextField(wrappingLabelWithString: message)
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false

            let row = NSStackView(views: [icon, label])
            row.orientation = .horizontal
            row.alignment = .top
            row.spacing = 6
            row.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(row)
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 14),
                icon.heightAnchor.constraint(equalToConstant: 14),
                icon.topAnchor.constraint(equalTo: label.topAnchor, constant: 1),
                row.topAnchor.constraint(equalTo: container.topAnchor),
                row.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                row.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
        }

        return container
    }
}

private final class ScheduledMessageButton: PointerButton {
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        contentTintColor = .labelColor
        setHoverAlpha(1)
    }

    override func mouseExited(with event: NSEvent) {
        contentTintColor = .secondaryLabelColor
        setHoverAlpha(0)
    }

    private let hoverBackground = CALayer()

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        wantsLayer = true
        hoverBackground.cornerRadius = 4
        hoverBackground.opacity = 0
        layer?.insertSublayer(hoverBackground, at: 0)
    }

    override func layout() {
        super.layout()
        hoverBackground.frame = bounds
        hoverBackground.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
    }

    private func setHoverAlpha(_ opacity: Float) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.14)
        CATransaction.setDisableActions(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        hoverBackground.opacity = opacity
        CATransaction.commit()
    }
}
