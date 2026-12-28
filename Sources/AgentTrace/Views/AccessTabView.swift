import AppKit

@MainActor
final class AccessTabView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("AccessGrantCardCell")

    var onHeightChanged: (() -> Void)?

    private let store: AccessAuditStore
    private var selectedTools: Set<AgentTool> = Set(AgentTool.allCases)
    private var filteredGrants: [AccessGrant] = []
    private var lastRenderedGrants: [AccessGrant]?
    private var lastRenderedTools: Set<AgentTool>?
    private var lastRenderedUndoCount: Int = -1
    private var lastRenderedAlert: String?
    private var lastRenderedErrors: [String: String] = [:]
    private let rootStack = NSStackView()
    private let alertContainer = NSView()
    private let alertLabel = NSTextField(wrappingLabelWithString: "")
    private var toolPillButtons: [AgentTool: PointerButton] = [:]
    private let summaryLabel = NSTextField(labelWithString: "")
    private let undoButton = PointerButton()
    private let scrollView = NSScrollView()
    private var scrollHeightConstraint: NSLayoutConstraint?
    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "No risky access grants found")
    private var errorMessages: [String: String] = [:]

    init(store: AccessAuditStore) {
        self.store = store
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setupViews()
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func compareAccounts() {
        let projects = T3CodeSessionSource.fetchProjects() + T3CodeSessionSource.fetchSecondaryProjects()
        let roots = Set(projects.compactMap(\.workspaceRoot).map(SharedCheckout.canonical)).sorted()
        let alert = NSAlert()
        alert.messageText = "Codex access by account"
        alert.informativeText = "Local configuration only. Project settings depend on trust. Runtime-only tools and environment availability are unknown."
        let picker = NSPopUpButton()
        picker.addItems(withTitles: ["Global configuration"] + roots)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 320))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.isVerticallyResizable = true
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        scroll.documentView = text
        let stack = NSStackView(views: [picker, scroll])
        stack.orientation = .vertical
        stack.frame = NSRect(x: 0, y: 0, width: 560, height: 360)
        picker.widthAnchor.constraint(equalToConstant: 560).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 560).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 320).isActive = true
        alert.accessoryView = stack
        alert.addButton(withTitle: "Done")
        alert.addButton(withTitle: "Refresh comparison")
        repeat {
            let project = picker.indexOfSelectedItem > 0 ? URL(fileURLWithPath: roots[picker.indexOfSelectedItem - 1]) : nil
            let rows = RouteAccess.compare(primary: CodexAuth.homeURL(),
                secondary: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex_secondary"),
                project: project)
            text.string = rows.map { row in
                row.name + "\n  Primary: " + row.primary + "    Secondary: " + row.secondary
            }.joined(separator: "\n\n")
        } while alert.runModal() == .alertSecondButtonReturn
    }

    private func setupViews() {
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 8
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        // Alert banner
        alertContainer.wantsLayer = true
        alertContainer.layer?.cornerRadius = 6
        alertContainer.layer?.borderWidth = 1
        alertContainer.translatesAutoresizingMaskIntoConstraints = false

        alertLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        alertLabel.textColor = .systemRed
        alertLabel.translatesAutoresizingMaskIntoConstraints = false

        let dismissButton = PointerButton()
        dismissButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss alert")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        dismissButton.imagePosition = .imageOnly
        dismissButton.isBordered = false
        dismissButton.contentTintColor = .secondaryLabelColor
        dismissButton.toolTip = "Dismiss alert"
        dismissButton.target = self
        dismissButton.action = #selector(handleDismissAlert)
        dismissButton.translatesAutoresizingMaskIntoConstraints = false

        let alertRow = NSStackView(views: [alertLabel, dismissButton])
        alertRow.orientation = .horizontal
        alertRow.alignment = .top
        alertRow.spacing = 6
        alertRow.translatesAutoresizingMaskIntoConstraints = false
        alertContainer.addSubview(alertRow)

        NSLayoutConstraint.activate([
            alertRow.topAnchor.constraint(equalTo: alertContainer.topAnchor, constant: 6),
            alertRow.leadingAnchor.constraint(equalTo: alertContainer.leadingAnchor, constant: 8),
            alertRow.trailingAnchor.constraint(equalTo: alertContainer.trailingAnchor, constant: -6),
            alertRow.bottomAnchor.constraint(equalTo: alertContainer.bottomAnchor, constant: -6),
            dismissButton.widthAnchor.constraint(equalToConstant: 16),
            dismissButton.heightAnchor.constraint(equalToConstant: 16),
        ])

        // Provider filter pill row
        let pillStack = NSStackView()
        pillStack.orientation = .horizontal
        pillStack.alignment = .centerY
        pillStack.spacing = 4
        pillStack.distribution = .fillProportionally
        pillStack.translatesAutoresizingMaskIntoConstraints = false
        pillStack.setContentHuggingPriority(.required, for: .vertical)

        for tool in AgentTool.allCases {
            let button = makeToolPill(for: tool)
            toolPillButtons[tool] = button
            pillStack.addArrangedSubview(button)
        }
        updateToolPillStyles()

        // Summary bar
        summaryLabel.font = .systemFont(ofSize: 11, weight: .medium)
        summaryLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        summaryLabel.lineBreakMode = .byTruncatingTail

        undoButton.title = "Undo"
        undoButton.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Undo last revoke")?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        undoButton.imagePosition = .imageLeading
        undoButton.isBordered = false
        undoButton.font = .systemFont(ofSize: 11, weight: .medium)
        undoButton.contentTintColor = .controlAccentColor
        undoButton.target = self
        undoButton.action = #selector(handleUndo)
        undoButton.translatesAutoresizingMaskIntoConstraints = false

        let summaryRow = NSStackView(views: [summaryLabel, undoButton])
        summaryRow.orientation = .horizontal
        summaryRow.alignment = .centerY
        summaryRow.spacing = 6
        summaryRow.translatesAutoresizingMaskIntoConstraints = false
        summaryRow.setContentHuggingPriority(.required, for: .vertical)

        // Scrollable virtualized list of grant cards
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("grantColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 6)
        tableView.style = .plain
        tableView.usesAutomaticRowHeights = false
        tableView.dataSource = self
        tableView.delegate = self

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = .systemFont(ofSize: 11.5)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(emptyLabel)

        rootStack.addArrangedSubview(alertContainer)
        rootStack.addArrangedSubview(pillStack)
        let compare = NSButton(title: "Compare Codex access…", target: self, action: #selector(compareAccounts))
        compare.controlSize = .small
        rootStack.addArrangedSubview(compare)
        rootStack.addArrangedSubview(summaryRow)
        rootStack.addArrangedSubview(scrollView)

        addSubview(rootStack)

        let heightConstraint = scrollView.heightAnchor.constraint(equalToConstant: 120)
        heightConstraint.priority = .defaultHigh
        self.scrollHeightConstraint = heightConstraint

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
            alertContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            pillStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            summaryRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            summaryRow.heightAnchor.constraint(equalToConstant: 18),
            scrollView.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            heightConstraint,
            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 8),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -8),
        ])

        updateAlertLayerColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAlertLayerColors()
        updateToolPillStyles()
    }

    private static func shortName(for tool: AgentTool) -> String {
        switch tool {
        case .claude: "Claude"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .gemini: "Gemini"
        }
    }

    private func makeToolPill(for tool: AgentTool) -> PointerButton {
        let button = PointerButton()
        button.title = Self.shortName(for: tool)
        button.image = Logo.nsImage(tool.logoResource, pointSize: 11)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.isBordered = false
        button.font = .systemFont(ofSize: 10, weight: .medium)
        button.wantsLayer = true
        button.layer?.cornerRadius = 5
        button.layer?.borderWidth = 1
        button.contentTintColor = .labelColor
        button.tag = AgentTool.allCases.firstIndex(of: tool) ?? 0
        button.target = self
        button.action = #selector(handleToolPillClicked(_:))
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        button.setContentHuggingPriority(.required, for: .vertical)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    private func updateToolPillStyles() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for tool in AgentTool.allCases {
                guard let button = toolPillButtons[tool] else { continue }
                let isSelected = selectedTools.contains(tool)
                if isSelected {
                    button.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
                    button.layer?.borderColor = NSColor.controlAccentColor.cgColor
                    button.contentTintColor = .labelColor
                } else {
                    button.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
                    button.layer?.borderColor = NSColor.separatorColor.cgColor
                    button.contentTintColor = .secondaryLabelColor
                }
            }
        }
    }

    @objc private func handleToolPillClicked(_ sender: PointerButton) {
        let index = sender.tag
        guard index >= 0 && index < AgentTool.allCases.count else { return }
        let tool = AgentTool.allCases[index]
        if selectedTools.contains(tool) {
            selectedTools.remove(tool)
            if selectedTools.isEmpty {
                selectedTools = Set(AgentTool.allCases)
            }
        } else {
            selectedTools.insert(tool)
        }
        updateToolPillStyles()
        reload()
    }

    private func updateAlertLayerColors() {
        alertContainer.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.1).cgColor
        alertContainer.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.3).cgColor
    }

    @discardableResult
    func reload() -> Bool {
        let filtered = store.grants.filter { selectedTools.contains($0.tool) }
        if lastRenderedGrants == filtered &&
            lastRenderedTools == selectedTools &&
            lastRenderedUndoCount == store.undoStack.count &&
            lastRenderedAlert == store.recentChangeAlert &&
            lastRenderedErrors == errorMessages {
            return false
        }
        lastRenderedGrants = filtered
        lastRenderedTools = selectedTools
        lastRenderedUndoCount = store.undoStack.count
        lastRenderedAlert = store.recentChangeAlert
        lastRenderedErrors = errorMessages
        filteredGrants = filtered

        // Alert banner
        if let alert = store.recentChangeAlert, !alert.isEmpty {
            alertLabel.stringValue = alert
            alertContainer.isHidden = false
        } else {
            alertContainer.isHidden = true
        }

        // Summary counts
        let highCount = filteredGrants.filter { $0.risk == .high }.count
        let medCount = filteredGrants.filter { $0.risk == .medium }.count
        let lowCount = filteredGrants.filter { $0.risk == .low }.count
        summaryLabel.attributedStringValue = makeSummaryAttributedString(high: highCount, med: medCount, low: lowCount)

        // Undo button
        if let lastBackup = store.undoStack.last {
            undoButton.isHidden = false
            undoButton.isEnabled = true
            undoButton.toolTip = "Undo revoke: \(lastBackup.grantTitle)"
        } else {
            undoButton.isHidden = true
            undoButton.isEnabled = false
            undoButton.toolTip = nil
        }

        let count = filteredGrants.count
        emptyLabel.isHidden = count > 0
        tableView.reloadData()

        let totalHeight: CGFloat
        if count == 0 {
            totalHeight = 0
        } else {
            let rowsHeight = filteredGrants.reduce(CGFloat(0)) { sum, grant in
                sum + Self.estimatedRowHeight(for: grant, errorMessage: errorMessages[grant.id])
            }
            totalHeight = rowsHeight + CGFloat(max(0, count - 1)) * tableView.intercellSpacing.height
        }
        let newHeight = min(max(totalHeight + 4, 56), 460)
        if scrollHeightConstraint?.constant != newHeight {
            scrollHeightConstraint?.constant = newHeight
            onHeightChanged?()
        }
        invalidateIntrinsicContentSize()
        return true
    }

    private static func estimatedRowHeight(for grant: AccessGrant, errorMessage: String?) -> CGFloat {
        let textRect = (grant.explanation as NSString).boundingRect(
            with: NSSize(width: 262, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: 10.5)],
            context: nil
        )
        let verticalPadding: CGFloat = 12 // box.contentViewMargins.height * 2
        let topRowHeight: CGFloat = 18
        let bottomRowHeight: CGFloat = 18
        let stackSpacing: CGFloat = 8 // 2 gaps * 4pt
        let errorHeight: CGFloat = errorMessage == nil ? 0 : 16
        return verticalPadding + topRowHeight + stackSpacing + ceil(textRect.height) + bottomRowHeight + errorHeight
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredGrants.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row >= 0, row < filteredGrants.count else { return 68 }
        let grant = filteredGrants[row]
        return Self.estimatedRowHeight(for: grant, errorMessage: errorMessages[grant.id])
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < filteredGrants.count else { return nil }
        let grant = filteredGrants[row]
        let cell: GrantCardCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? GrantCardCellView {
            cell = reused
        } else {
            cell = GrantCardCellView()
            cell.identifier = Self.cellIdentifier
        }
        cell.configure(
            with: grant,
            error: errorMessages[grant.id],
            target: self,
            openAction: #selector(handleOpenGrant(_:)),
            revokeAction: #selector(handleRevokeGrant(_:))
        )
        return cell
    }

    private func makeSummaryAttributedString(high: Int, med: Int, low: Int) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
        ]
        let sepAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]

        var hAttrs = baseAttrs
        hAttrs[.foregroundColor] = NSColor.systemRed
        result.append(NSAttributedString(string: "\(high) High", attributes: hAttrs))

        result.append(NSAttributedString(string: " · ", attributes: sepAttrs))

        var mAttrs = baseAttrs
        mAttrs[.foregroundColor] = NSColor.systemOrange
        result.append(NSAttributedString(string: "\(med) Med", attributes: mAttrs))

        result.append(NSAttributedString(string: " · ", attributes: sepAttrs))

        var lAttrs = baseAttrs
        lAttrs[.foregroundColor] = NSColor.secondaryLabelColor
        result.append(NSAttributedString(string: "\(low) Low", attributes: lAttrs))

        return result
    }

    @objc private func handleDismissAlert() {
        store.clearAlert()
        reload()
    }

    @objc private func handleUndo() {
        do {
            try store.undoLastRevoke()
            errorMessages.removeAll()
        } catch {
            if let last = store.undoStack.last {
                errorMessages[last.grantTitle] = error.localizedDescription
            }
        }
        reload()
    }

    @objc private func handleOpenGrant(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let grant = store.grants.first(where: { $0.id == id }) else { return }
        NSWorkspace.shared.open(grant.fileURL)
    }

    @objc private func handleRevokeGrant(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let grant = store.grants.first(where: { $0.id == id }) else { return }
        do {
            try store.revoke(grant)
            errorMessages.removeValue(forKey: id)
        } catch {
            errorMessages[id] = error.localizedDescription
        }
        reload()
    }
}

private final class GrantCardCellView: NSTableCellView {
    private let box = NSBox()
    private let logoView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let riskPill = NSBox()
    private let riskLabel = NSTextField(labelWithString: "")
    private let explanationLabel = NSTextField(wrappingLabelWithString: "")
    private let kindLabel = NSTextField(labelWithString: "")
    private let openButton = PointerButton()
    private let revokeButton = PointerButton()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupViews() {
        box.boxType = .custom
        box.cornerRadius = 6
        box.borderWidth = 0.5
        box.borderColor = .separatorColor
        box.fillColor = .controlBackgroundColor
        box.contentViewMargins = NSSize(width: 8, height: 6)
        box.translatesAutoresizingMaskIntoConstraints = false

        let cardStack = NSStackView()
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 4
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        // Top row: logo, title, risk pill
        logoView.contentTintColor = .labelColor
        logoView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        riskPill.boxType = .custom
        riskPill.cornerRadius = 4
        riskPill.borderWidth = 0
        riskPill.contentViewMargins = NSSize(width: 5, height: 1.5)
        riskPill.translatesAutoresizingMaskIntoConstraints = false
        riskPill.setContentHuggingPriority(.required, for: .horizontal)
        riskPill.setContentCompressionResistancePriority(.required, for: .horizontal)

        riskLabel.font = .systemFont(ofSize: 9.5, weight: .semibold)
        riskLabel.translatesAutoresizingMaskIntoConstraints = false
        if let pillContent = riskPill.contentView {
            pillContent.addSubview(riskLabel)
            NSLayoutConstraint.activate([
                riskLabel.topAnchor.constraint(equalTo: pillContent.topAnchor),
                riskLabel.leadingAnchor.constraint(equalTo: pillContent.leadingAnchor),
                riskLabel.trailingAnchor.constraint(equalTo: pillContent.trailingAnchor),
                riskLabel.bottomAnchor.constraint(equalTo: pillContent.bottomAnchor),
            ])
        }

        let topRow = NSStackView(views: [logoView, titleLabel, riskPill])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6
        topRow.translatesAutoresizingMaskIntoConstraints = false

        // Middle row: explanation
        explanationLabel.font = .systemFont(ofSize: 10.5)
        explanationLabel.textColor = .secondaryLabelColor
        explanationLabel.translatesAutoresizingMaskIntoConstraints = false

        // Bottom row: kind label + Open / Revoke actions
        kindLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        kindLabel.textColor = .secondaryLabelColor
        kindLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        openButton.title = "Open"
        openButton.image = NSImage(systemSymbolName: "arrow.up.right.square", accessibilityDescription: "Open file")?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .medium))
        openButton.imagePosition = .imageLeading
        openButton.isBordered = false
        openButton.font = .systemFont(ofSize: 10.5, weight: .medium)
        openButton.contentTintColor = .secondaryLabelColor

        revokeButton.title = "Revoke"
        revokeButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Revoke grant")?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .medium))
        revokeButton.imagePosition = .imageLeading
        revokeButton.isBordered = false
        revokeButton.font = .systemFont(ofSize: 10.5, weight: .medium)
        revokeButton.contentTintColor = .systemRed
        revokeButton.toolTip = "Revoke this access grant"

        let bottomRow = NSStackView(views: [kindLabel, openButton, revokeButton])
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 8
        bottomRow.translatesAutoresizingMaskIntoConstraints = false

        errorLabel.font = .systemFont(ofSize: 10)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false

        cardStack.addArrangedSubview(topRow)
        cardStack.addArrangedSubview(explanationLabel)
        cardStack.addArrangedSubview(bottomRow)
        cardStack.addArrangedSubview(errorLabel)

        addSubview(box)

        if let contentView = box.contentView {
            contentView.addSubview(cardStack)
            NSLayoutConstraint.activate([
                cardStack.topAnchor.constraint(equalTo: contentView.topAnchor),
                cardStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                cardStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                cardStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                logoView.widthAnchor.constraint(equalToConstant: 12),
                logoView.heightAnchor.constraint(equalToConstant: 12),
                topRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
                explanationLabel.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
                bottomRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
                errorLabel.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
            ])
        }

        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func configure(
        with grant: AccessGrant,
        error: String?,
        target: AnyObject,
        openAction: Selector,
        revokeAction: Selector
    ) {
        logoView.image = Logo.nsImage(grant.tool.logoResource, pointSize: 12)
        titleLabel.stringValue = grant.title

        let riskColor: NSColor
        switch grant.risk {
        case .high: riskColor = .systemRed
        case .medium: riskColor = .systemOrange
        case .low: riskColor = .secondaryLabelColor
        }
        riskPill.fillColor = riskColor.withAlphaComponent(0.14)
        riskLabel.stringValue = grant.risk.label
        riskLabel.textColor = riskColor

        explanationLabel.stringValue = grant.explanation
        kindLabel.stringValue = "\(grant.tool.displayName) · \(grant.kind.displayName)"

        openButton.toolTip = grant.fileURL.path
        openButton.target = target
        openButton.action = openAction
        openButton.identifier = NSUserInterfaceItemIdentifier(grant.id)

        if grant.revokeAction != nil {
            revokeButton.isHidden = false
            revokeButton.target = target
            revokeButton.action = revokeAction
            revokeButton.identifier = NSUserInterfaceItemIdentifier(grant.id)
        } else {
            revokeButton.isHidden = true
            revokeButton.target = nil
            revokeButton.identifier = nil
        }

        if let error {
            errorLabel.stringValue = error
            errorLabel.isHidden = false
        } else {
            errorLabel.stringValue = ""
            errorLabel.isHidden = true
        }
    }
}
