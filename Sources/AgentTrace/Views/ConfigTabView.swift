import AppKit

@MainActor
final class ConfigTabView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private static let columnIdentifier = NSUserInterfaceItemIdentifier("ConfigColumn")
    private static let rowIdentifier = NSUserInterfaceItemIdentifier("ConfigRowCell")

    var onHeightChanged: (() -> Void)?

    private let store: ConfigStore
    private var selectedCategory: ConfigCategory? = nil
    private var selectedTools: Set<AgentTool> = [.codex]
    private var searchQuery: String = ""
    private var expandedIDs: Set<String> = []
    private var filteredItems: [ConfigItem] = []
    private var lastRenderedItems: [ConfigItem]?
    private var lastRenderedCategory: ConfigCategory?
    private var lastRenderedTools: Set<AgentTool> = []
    private var lastRenderedSearchQuery: String = ""
    private var lastRenderedExpandedIDs: Set<String> = []

    private let searchField = NSSearchField()
    private let filterPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let countLabel = NSTextField(labelWithString: "")
    private var toolPillButtons: [AgentTool: PointerButton] = [:]
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "No global configs found")
    private var scrollHeightConstraint: NSLayoutConstraint?

    init(store: ConfigStore) {
        self.store = store
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateToolPillStyles()
    }

    private func setupUI() {
        searchField.controlSize = .small
        searchField.font = .systemFont(ofSize: 11)
        searchField.placeholderString = "Filter configs…"
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(handleSearchChanged)
        searchField.translatesAutoresizingMaskIntoConstraints = false

        filterPopup.controlSize = .small
        filterPopup.font = .systemFont(ofSize: 11)
        filterPopup.translatesAutoresizingMaskIntoConstraints = false
        filterPopup.addItem(withTitle: "All")
        filterPopup.lastItem?.representedObject = nil
        for category in ConfigCategory.allCases {
            filterPopup.addItem(withTitle: category.displayName)
            filterPopup.lastItem?.representedObject = category.rawValue
        }
        filterPopup.target = self
        filterPopup.action = #selector(handleFilterChanged)

        countLabel.font = .systemFont(ofSize: 10.5)
        countLabel.textColor = .secondaryLabelColor
        countLabel.setContentHuggingPriority(.required, for: .horizontal)

        let filterSpacer = NSView()
        filterSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let filterRow = NSStackView(views: [filterPopup, filterSpacer, countLabel])
        filterRow.orientation = .horizontal
        filterRow.alignment = .centerY
        filterRow.spacing = 8
        filterRow.translatesAutoresizingMaskIntoConstraints = false

        let pillStack = NSStackView()
        pillStack.orientation = .horizontal
        pillStack.alignment = .centerY
        pillStack.spacing = 4
        pillStack.distribution = .fillProportionally
        pillStack.translatesAutoresizingMaskIntoConstraints = false

        for tool in AgentTool.allCases {
            let button = makeToolPill(for: tool)
            toolPillButtons[tool] = button
            pillStack.addArrangedSubview(button)
        }
        updateToolPillStyles()

        let column = NSTableColumn(identifier: Self.columnIdentifier)
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 4)
        tableView.style = .plain
        tableView.usesAutomaticRowHeights = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = tableView
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let heightConstraint = scrollView.heightAnchor.constraint(equalToConstant: 120)
        heightConstraint.priority = .defaultLow
        self.scrollHeightConstraint = heightConstraint

        let rootStack = NSStackView(views: [searchField, pillStack, filterRow, scrollView])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.distribution = .fill
        rootStack.spacing = 6
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(rootStack)
        addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),

            searchField.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            pillStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            filterRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            heightConstraint,
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])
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

    @objc private func handleSearchChanged() {
        let next = searchField.stringValue
        guard next != searchQuery else { return }
        searchQuery = next
        reload()
    }

    func controlTextDidChange(_ obj: Notification) {
        handleSearchChanged()
    }

    @discardableResult
    func reload() -> Bool {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = store.items.filter { item in
            if let selectedCategory, item.category != selectedCategory {
                return false
            }
            if !selectedTools.contains(item.tool) {
                return false
            }
            if !trimmedQuery.isEmpty {
                let matchesTitle = item.title.localizedCaseInsensitiveContains(trimmedQuery)
                let matchesSubtitle = item.subtitle?.localizedCaseInsensitiveContains(trimmedQuery) ?? false
                let matchesTool = item.tool.displayName.localizedCaseInsensitiveContains(trimmedQuery)
                if !matchesTitle && !matchesSubtitle && !matchesTool {
                    return false
                }
            }
            return true
        }

        if lastRenderedItems == filtered
            && lastRenderedCategory == selectedCategory
            && lastRenderedTools == selectedTools
            && lastRenderedSearchQuery == searchQuery
            && lastRenderedExpandedIDs == expandedIDs
        {
            return false
        }
        lastRenderedItems = filtered
        lastRenderedCategory = selectedCategory
        lastRenderedTools = selectedTools
        lastRenderedSearchQuery = searchQuery
        lastRenderedExpandedIDs = expandedIDs
        filteredItems = filtered

        countLabel.stringValue = filtered.count == 1 ? "1 item" : "\(filtered.count) items"

        let isEmpty = filtered.isEmpty
        emptyLabel.isHidden = !isEmpty
        tableView.isHidden = isEmpty

        tableView.reloadData()
        updateScrollHeight()
        return true
    }

    private func toggleExpand(for id: String) {
        if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
        reload()
    }

    private static func rowHeight(for item: ConfigItem, isExpanded: Bool) -> CGFloat {
        let hasSubtitle = item.subtitle.map { !$0.isEmpty } ?? false
        var height: CGFloat = hasSubtitle ? 54 : 36
        if isExpanded {
            let previewText = item.previewLines.isEmpty ? "(No preview available)" : item.previewLines
            let lineCount = previewText.split(separator: "\n", omittingEmptySubsequences: false).count
            let clampedLines = min(max(lineCount, 1), 16)
            height += 4 + 3 + CGFloat(clampedLines) * 13.5 + 8
        }
        return height
    }

    private func updateScrollHeight() {
        let totalHeight: CGFloat
        if filteredItems.isEmpty {
            totalHeight = 56
        } else {
            let rowsHeight = filteredItems.reduce(CGFloat(0)) { sum, item in
                sum + Self.rowHeight(for: item, isExpanded: expandedIDs.contains(item.id))
            }
            let spacing = tableView.intercellSpacing.height * CGFloat(max(0, filteredItems.count - 1))
            totalHeight = rowsHeight + spacing
        }
        let newHeight = min(max(totalHeight + 4, 56), 460)
        let changed = scrollHeightConstraint?.constant != newHeight
        scrollHeightConstraint?.constant = newHeight
        invalidateIntrinsicContentSize()
        if changed {
            onHeightChanged?()
        }
    }

    @objc private func handleFilterChanged() {
        if let raw = filterPopup.selectedItem?.representedObject as? String {
            selectedCategory = ConfigCategory(rawValue: raw)
        } else {
            selectedCategory = nil
        }
        reload()
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredItems.count
    }

    // MARK: - NSTableViewDelegate

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row >= 0 && row < filteredItems.count else { return 36 }
        let item = filteredItems[row]
        return Self.rowHeight(for: item, isExpanded: expandedIDs.contains(item.id))
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < filteredItems.count else { return nil }
        let item = filteredItems[row]
        let isExpanded = expandedIDs.contains(item.id)

        let cell: ConfigRowView
        if let reused = tableView.makeView(withIdentifier: Self.rowIdentifier, owner: self) as? ConfigRowView {
            cell = reused
        } else {
            cell = ConfigRowView()
            cell.identifier = Self.rowIdentifier
        }
        cell.configure(item: item, isExpanded: isExpanded) { [weak self] in
            self?.toggleExpand(for: item.id)
        }
        return cell
    }
}

@MainActor
private final class ConfigRowView: NSBox {
    private var item: ConfigItem?
    private var onToggleExpand: (() -> Void)?

    private let chevronButton = PointerButton()
    private let logoView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    private let openButton = PointerButton()
    private let revealButton = PointerButton()
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let previewDivider = NSBox()
    private let previewLabel = NSTextField(wrappingLabelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        boxType = .custom
        cornerRadius = 6
        borderWidth = 1
        contentViewMargins = NSSize(width: 8, height: 6)
        updateBoxColors()
        buildContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBoxColors()
    }

    private func updateBoxColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            borderColor = .separatorColor.withAlphaComponent(0.35)
            fillColor = .quaternaryLabelColor.withAlphaComponent(0.08)
        }
    }

    private func buildContent() {
        configureIconButton(
            chevronButton,
            symbol: "chevron.right",
            pointSize: 9,
            tooltip: "Expand preview",
            size: 16,
            action: #selector(handleToggleExpand)
        )

        logoView.contentTintColor = .labelColor
        logoView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logoView.widthAnchor.constraint(equalToConstant: 12),
            logoView.heightAnchor.constraint(equalToConstant: 12),
        ])

        titleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.usesSingleLineMode = true
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        badgeLabel.font = .systemFont(ofSize: 9.5, weight: .medium)
        badgeLabel.textColor = .secondaryLabelColor
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        configureIconButton(
            openButton,
            symbol: "arrow.up.right.square",
            pointSize: 10.5,
            tooltip: "Open file",
            size: 18,
            action: #selector(handleOpenFile)
        )
        configureIconButton(
            revealButton,
            symbol: "folder",
            pointSize: 10.5,
            tooltip: "Reveal in Finder",
            size: 18,
            action: #selector(handleRevealInFinder)
        )

        let headerRow = NSStackView(views: [chevronButton, logoView, titleLabel, badgeLabel, openButton, revealButton])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 4
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let click = NSClickGestureRecognizer(target: self, action: #selector(handleHeaderClick(_:)))
        headerRow.addGestureRecognizer(click)

        subtitleLabel.font = .systemFont(ofSize: 10.5)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.usesSingleLineMode = true
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        previewDivider.boxType = .separator
        previewDivider.translatesAutoresizingMaskIntoConstraints = false

        previewLabel.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        previewLabel.textColor = .secondaryLabelColor
        previewLabel.isSelectable = true
        previewLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [headerRow, subtitleLabel, previewDivider, previewLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false

        guard let container = contentView else { return }
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),

            headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            previewDivider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            previewLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    func configure(item: ConfigItem, isExpanded: Bool, onToggleExpand: @escaping () -> Void) {
        self.item = item
        self.onToggleExpand = onToggleExpand

        let chevronSymbol = isExpanded ? "chevron.down" : "chevron.right"
        let chevronConfig = NSImage.SymbolConfiguration(pointSize: 9, weight: .medium)
        let chevronTooltip = isExpanded ? "Collapse preview" : "Expand preview"
        chevronButton.image = NSImage(systemSymbolName: chevronSymbol, accessibilityDescription: chevronTooltip)?
            .withSymbolConfiguration(chevronConfig)
        chevronButton.toolTip = chevronTooltip

        logoView.image = Logo.nsImage(item.tool.logoResource, pointSize: 12)
        titleLabel.stringValue = item.title
        badgeLabel.stringValue = item.category.displayName

        if let subtitle = item.subtitle, !subtitle.isEmpty {
            subtitleLabel.stringValue = subtitle
            subtitleLabel.isHidden = false
        } else {
            subtitleLabel.stringValue = ""
            subtitleLabel.isHidden = true
        }

        if isExpanded {
            let previewText = item.previewLines.isEmpty ? "(No preview available)" : item.previewLines
            previewLabel.stringValue = previewText
            previewDivider.isHidden = false
            previewLabel.isHidden = false
        } else {
            previewLabel.stringValue = ""
            previewDivider.isHidden = true
            previewLabel.isHidden = true
        }
    }

    private func configureIconButton(
        _ button: PointerButton,
        symbol: String,
        pointSize: CGFloat,
        tooltip: String,
        size: CGFloat,
        action: Selector
    ) {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(config)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.bezelStyle = .inline
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: size),
            button.heightAnchor.constraint(equalToConstant: size),
        ])
    }

    @objc private func handleHeaderClick(_ recognizer: NSClickGestureRecognizer) {
        let openPoint = recognizer.location(in: openButton)
        if openButton.bounds.contains(openPoint) { return }
        let revealPoint = recognizer.location(in: revealButton)
        if revealButton.bounds.contains(revealPoint) { return }
        let chevronPoint = recognizer.location(in: chevronButton)
        if chevronButton.bounds.contains(chevronPoint) { return }
        onToggleExpand?()
    }

    @objc private func handleToggleExpand() {
        onToggleExpand?()
    }

    @objc private func handleOpenFile() {
        guard let item else { return }
        NSWorkspace.shared.open(item.fileURL)
    }

    @objc private func handleRevealInFinder() {
        guard let item else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
    }
}
