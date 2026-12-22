import AppKit

final class ProviderCardView: NSView {
    init(provider: any UsageProvider, state: ProviderState, showResetCountdown: Bool = true) {
        super.init(frame: .zero)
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
        if let plan = state.displayedUsage?.planLabel {
            let planLabel = NSTextField(labelWithString: plan)
            planLabel.font = .systemFont(ofSize: 12)
            planLabel.textColor = .secondaryLabelColor
            planLabel.setContentHuggingPriority(.required, for: .horizontal)
            headerViews.append(planLabel)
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
        box.contentViewMargins = NSSize(width: 10, height: 10)
        box.translatesAutoresizingMaskIntoConstraints = false

        let content = makeContentView(state: state, showResetCountdown: showResetCountdown)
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

    private func makeContentView(state: ProviderState, showResetCountdown: Bool) -> NSView {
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
            var bars: [NSView] = [
                UsageBarView(title: usage.windowLabelPrefix + "5-hour", window: usage.fiveHour, showResetCountdown: showResetCountdown),
                UsageBarView(title: usage.windowLabelPrefix + "Weekly", window: usage.weekly, showResetCountdown: showResetCountdown, resetStyle: .weekday),
            ]
            for scoped in usage.modelFiveHour {
                bars.append(UsageBarView(title: scoped.title, window: scoped.window, showResetCountdown: showResetCountdown))
            }
            for scoped in usage.modelWeekly {
                bars.append(UsageBarView(title: scoped.title, window: scoped.window, showResetCountdown: showResetCountdown, resetStyle: .weekday))
            }
            if let monthly = usage.monthly {
                bars.append(UsageBarView(title: "Monthly", window: monthly, showResetCountdown: showResetCountdown, resetStyle: .date))
            }
            if let resetCredits = usage.resetCredits {
                let count = resetCredits.availableCount
                let noun = count == 1 ? "reset" : "resets"
                var summary = "\(count) \(noun) available"
                if count > 0, !resetCredits.expirations.isEmpty {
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
            stack.spacing = 10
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
