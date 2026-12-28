import AppKit

enum MenuTab: Int {
    case usage = 0
    case config = 1
    case access = 2
}

@MainActor
final class MenuViewController: NSViewController {
    private let store: UsageStore
    private let sessionStore: SessionStore
    private let configStore: ConfigStore
    private let accessStore: AccessAuditStore
    private let settings: AppSettings
    private let onCloseMenu: () -> Void
    private let onOpenSettings: () -> Void
    private let onSelectSession: ((AgentSession) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var activeTab: MenuTab
    private var lastLaidOutTab: MenuTab?

    private final class MenuRoot: NSView {
        let stack = NSStackView()
        // The controller's root can retain the previous popover height after a tab change.
        override var fittingSize: NSSize {
            NSSize(width: 320, height: stack.fittingSize.height + 32)
        }
    }
    private let root = MenuRoot()
    private var contentStack: NSStackView { root.stack }
    private let tabControl = NSSegmentedControl(labels: ["Usage", "Config", "Access"], trackingMode: .selectOne, target: nil, action: nil)
    private let sessionsContainer = NSStackView()
    private final class UsageStack: NSStackView {
        override var isFlipped: Bool { true }
    }
    var maximumUsageHeight = max(300, (NSScreen.main?.visibleFrame.height ?? 800) - 180)
    let usageScroll = NSScrollView()
    private let divider = NSBox()
    private let cardsContainer = NSStackView()
    private var configTabView: ConfigTabView?
    private var accessTabView: AccessTabView?
    private let refreshButton = PointerButton()
    private let footerLabel = NSTextField(labelWithString: "")

    init(
        store: UsageStore,
        sessionStore: SessionStore? = nil,
        configStore: ConfigStore? = nil,
        accessStore: AccessAuditStore? = nil,
        settings: AppSettings? = nil,
        initialTab: MenuTab = .usage,
        onCloseMenu: @escaping () -> Void = {},
        onOpenSettings: @escaping () -> Void = {},
        onSelectSession: ((AgentSession) -> Void)? = nil
    ) {
        self.store = store
        self.sessionStore = sessionStore ?? .shared
        self.configStore = configStore ?? .shared
        self.accessStore = accessStore ?? .shared
        self.settings = settings ?? .shared
        self.activeTab = initialTab
        self.onCloseMenu = onCloseMenu
        self.onOpenSettings = onOpenSettings
        self.onSelectSession = onSelectSession
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func loadView() {
        root.translatesAutoresizingMaskIntoConstraints = false

        // Header
        let titleLabel = NSTextField(labelWithString: "Agent Trace")
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let settingsButton = makeIconButton(symbol: "gearshape", tooltip: "Settings", keyEquivalent: ",", action: #selector(handleSettings))
        configureIconButton(refreshButton, symbol: "arrow.clockwise", tooltip: "Refresh now", keyEquivalent: "r", action: #selector(handleRefresh))

        let header = NSStackView(views: [titleLabel, spacer, settingsButton, refreshButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 4
        header.translatesAutoresizingMaskIntoConstraints = false

        sessionsContainer.orientation = .vertical
        sessionsContainer.alignment = .leading
        sessionsContainer.spacing = 6
        sessionsContainer.translatesAutoresizingMaskIntoConstraints = false

        // Provider cards stack
        cardsContainer.orientation = .vertical
        cardsContainer.alignment = .leading
        cardsContainer.spacing = 12
        cardsContainer.translatesAutoresizingMaskIntoConstraints = false

        // Divider
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        // Footer
        footerLabel.font = .systemFont(ofSize: 11)
        footerLabel.textColor = .secondaryLabelColor
        footerLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footerLabel.lineBreakMode = .byTruncatingTail

        let quitButton = PointerButton(title: "Quit", target: self, action: #selector(handleQuit))
        quitButton.isBordered = false
        quitButton.font = .systemFont(ofSize: 11)
        quitButton.contentTintColor = .secondaryLabelColor
        quitButton.toolTip = "Quit Agent Trace"
        quitButton.keyEquivalent = "q"
        quitButton.keyEquivalentModifierMask = .command

        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let footer = NSStackView(views: [footerLabel, footerSpacer, quitButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false

        tabControl.controlSize = .small
        tabControl.segmentDistribution = .fillEqually
        tabControl.selectedSegment = activeTab.rawValue
        tabControl.target = self
        tabControl.action = #selector(handleTabChange(_:))
        tabControl.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(header)
        contentStack.addArrangedSubview(tabControl)
        let usage = UsageStack(views: [sessionsContainer, cardsContainer])
        usage.orientation = .vertical
        usage.alignment = .leading
        usage.spacing = 12
        usage.translatesAutoresizingMaskIntoConstraints = false
        usageScroll.drawsBackground = false
        usageScroll.hasVerticalScroller = true
        usageScroll.autohidesScrollers = true
        usageScroll.documentView = usage
        contentStack.addArrangedSubview(usageScroll)
        let fitUsage = usageScroll.heightAnchor.constraint(equalTo: usage.heightAnchor)
        fitUsage.priority = .defaultLow
        fitUsage.isActive = true
        contentStack.addArrangedSubview(divider)
        contentStack.addArrangedSubview(footer)

        root.addSubview(contentStack)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 320),
            contentStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            contentStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            header.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            tabControl.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            usageScroll.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            usageScroll.heightAnchor.constraint(lessThanOrEqualToConstant: maximumUsageHeight),
            usage.leadingAnchor.constraint(equalTo: usageScroll.contentView.leadingAnchor),
            usage.topAnchor.constraint(equalTo: usageScroll.contentView.topAnchor),
            usage.widthAnchor.constraint(equalTo: usageScroll.contentView.widthAnchor),
            sessionsContainer.widthAnchor.constraint(equalTo: usage.widthAnchor),
            cardsContainer.widthAnchor.constraint(equalTo: usage.widthAnchor),
            divider.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            settingsButton.centerYAnchor.constraint(equalTo: refreshButton.centerYAnchor),
        ])

        self.view = root
        reloadContent()
        observeChanges()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        sessionStore.isPopoverOpen = true
        Task {
            await store.refresh()
            await sessionStore.refresh()
        }
        if configStore.lastScanned == nil {
            configStore.scan()
        }
        if accessStore.lastScanned == nil {
            accessStore.scan()
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        sessionStore.isPopoverOpen = false
    }

    private func observeChanges() {
        let center = NotificationCenter.default
        let usageHandler: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.activeTab == .usage {
                    self.reloadContent()
                } else {
                    self.updateFooter()
                }
            }
        }
        observers.append(center.addObserver(forName: UsageStore.didChangeNotification, object: store, queue: .main, using: usageHandler))
        observers.append(center.addObserver(forName: SessionStore.didChangeNotification, object: sessionStore, queue: .main, using: usageHandler))
        observers.append(center.addObserver(forName: ContinuationStore.didChangeNotification, object: nil, queue: .main, using: usageHandler))
        observers.append(center.addObserver(forName: AppSettings.didChangeNotification, object: settings, queue: .main, using: usageHandler))
        observers.append(center.addObserver(forName: AppSettings.dismissedSessionsChangedNotification, object: settings, queue: .main, using: usageHandler))
        observers.append(center.addObserver(forName: PowerAssertionManager.didChangeNotification, object: nil, queue: .main, using: usageHandler))
        observers.append(center.addObserver(forName: ConfigStore.didChangeNotification, object: configStore, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.activeTab == .config else { return }
                self.reloadContent()
            }
        })
        observers.append(center.addObserver(forName: AccessAuditStore.didChangeNotification, object: accessStore, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.activeTab == .access else { return }
                self.reloadContent()
            }
        })
    }

    @objc private func handleTabChange(_ sender: NSSegmentedControl) {
        guard let tab = MenuTab(rawValue: sender.selectedSegment) else { return }
        activeTab = tab
        if tab == .config {
            configStore.scan()
        } else if tab == .access {
            accessStore.scan()
        }
        reloadContent()
    }

    @objc private func reloadSchedules() {
        ContinuationStore.shared.reloadFromDisk()
        reloadContent()
    }

    func reloadContent() {
        for subview in sessionsContainer.arrangedSubviews {
            sessionsContainer.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        for subview in cardsContainer.arrangedSubviews {
            cardsContainer.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        let isUsage = activeTab == .usage
        let tabChanged = lastLaidOutTab != activeTab
        lastLaidOutTab = activeTab
        var tabContentChanged = tabChanged || isUsage

        if activeTab == .config {
            let tabView = ensureConfigTabView()
            tabView.isHidden = false
            accessTabView?.isHidden = true
            tabContentChanged = tabView.reload() || tabChanged
        } else if activeTab == .access {
            let tabView = ensureAccessTabView()
            tabView.isHidden = false
            configTabView?.isHidden = true
            tabContentChanged = tabView.reload() || tabChanged
        } else {
            configTabView?.isHidden = true
            accessTabView?.isHidden = true
        }

        if isUsage, store === UsageStore.shared, let issue = ContinuationStore.shared.persistenceError {
            let label = NSTextField(wrappingLabelWithString: "Scheduled sends paused. " + issue)
            label.preferredMaxLayoutWidth = 280
            cardsContainer.addArrangedSubview(label)
            cardsContainer.addArrangedSubview(NSButton(title: "Reload schedules", target: self,
                action: #selector(reloadSchedules)))
        }

        if isUsage && settings.sessionMonitoringEnabled {
            if !sessionStore.unavailableSources.isEmpty {
                let names = sessionStore.unavailableSources.sorted().joined(separator: ", ")
                let warning = NSTextField(wrappingLabelWithString: names + " session data unavailable. Showing last known state.")
                warning.preferredMaxLayoutWidth = 280
                sessionsContainer.addArrangedSubview(warning)
            }
            let allActive = sessionStore.activeSessions
            let hiddenCount = allActive.filter { settings.isSessionDismissed($0.id) }.count
            let listed = allActive.filter { !settings.isSessionDismissed($0.id) }
            let list = SessionListView(
                sessions: listed,
                hiddenCount: hiddenCount,
                continuationState: { [weak self] session in
                    guard let self else { return nil }
                    if let pending = ContinuationStore.shared.pendingContinuation(for: session.id) {
                        return .scheduled(pending.scheduledFor)
                    }
                    if let resetAt = self.blockedResetDate(for: session.providerID) {
                        return .canSchedule(resetAt)
                    }
                    return nil
                },
                onSelect: { [weak self] session in
                    self?.handleSessionSelect(session)
                },
                onDismiss: { [weak self] session in
                    self?.settings.dismissSession(session.id)
                },
                onRestoreHidden: { [weak self] in
                    self?.settings.restoreDismissedSessions()
                },
                onToggleContinuation: { [weak self] session in
                    self?.handleToggleContinuation(for: session)
                }
            )
            sessionsContainer.addArrangedSubview(list)
            for session in sessionStore.recentCompletedSessions.filter({
                ($0.state == .failed || $0.state == .interrupted) && !$0.isSubagent &&
                    $0.latestRunID != nil && CodexAccountSelection.home(for: $0.providerID) != nil &&
                    !settings.isSessionDismissed($0.id)
            }).prefix(3) {
                let button = RecoveryButton(session: session)
                sessionsContainer.addArrangedSubview(button)
                button.widthAnchor.constraint(equalTo: sessionsContainer.widthAnchor).isActive = true
            }
            list.widthAnchor.constraint(equalTo: sessionsContainer.widthAnchor).isActive = true
            sessionsContainer.isHidden = false
        } else {
            sessionsContainer.isHidden = true
        }

        usageScroll.isHidden = !isUsage
        if isUsage {
            let visibleProviders = store.providers.filter { settings.isVisible($0) }
            if visibleProviders.isEmpty {
                let emptyLabel = NSTextField(wrappingLabelWithString: "All providers hidden — enable them in Settings.")
                emptyLabel.font = .systemFont(ofSize: 12)
                emptyLabel.textColor = .secondaryLabelColor
                emptyLabel.translatesAutoresizingMaskIntoConstraints = false
                cardsContainer.addArrangedSubview(emptyLabel)
                emptyLabel.widthAnchor.constraint(equalTo: cardsContainer.widthAnchor).isActive = true
            } else {
                let codex = CodexAccountSelection.Display(
                    visible: visibleProviders, showAll: settings.showAllCodexAccounts,
                    override: settings.selectedCodexAccountID, sessions: sessionStore.sessions)
                for provider in visibleProviders {
                    let isCodex = provider is CodexProvider
                    if isCodex && provider.id != codex.shown.first?.id { continue }
                    let displayed: [any UsageProvider] = isCodex ? codex.shown : [provider]
                    let card = ProviderCardView(
                        sections: displayed.map { account in
                            .init(provider: account, state: store.state(for: account),
                                  email: displayed.count > 1 ? (account as? CodexProvider)?.identity?.email : nil,
                                  pending: ContinuationStore.shared.pendingItems.filter { $0.providerID == account.id })
                        },
                        showResetCountdown: settings.showResetCountdown,
                        accounts: isCodex ? codex.choices : [],
                        onSelectAccount: { [weak self] id in
                            if let id { self?.settings.selectedCodexAccountID = id }
                            self?.settings.showAllCodexAccounts = id == nil
                        },
                        onScheduleResume: { [weak self] account in
                            guard let self else { return }
                            let reset = self.blockedResetDate(for: account.id) ?? self.upcomingResetDate(for: account.id)
                            self.onCloseMenu()
                            Task {
                                try? await self.presentScheduleResumeDialog(
                                    for: account, resetAt: reset ?? Date().addingTimeInterval(3600)
                                )
                            }
                        },
                        onEditResume: { [weak self] item in
                            guard let self, let account = displayed.first(where: { $0.id == item.providerID }) else { return }
                            self.onCloseMenu()
                            Task {
                                try? await self.presentScheduleResumeDialog(for: account, resetAt: item.scheduledFor, editing: item)
                            }
                        },
                        onCancelResume: { ContinuationStore.shared.cancel(id: $0) }
                    )
                    cardsContainer.addArrangedSubview(card)
                    card.widthAnchor.constraint(equalTo: cardsContainer.widthAnchor).isActive = true
                }
            }
        }

        updateFooter()

        contentStack.setCustomSpacing(activeTab == .config ? 6 : 12, after: divider)
        if tabContentChanged {
            view.layoutSubtreeIfNeeded()
            preferredContentSize = view.fittingSize
        }
    }

    private func ensureConfigTabView() -> ConfigTabView {
        if let existing = configTabView { return existing }
        let tabView = ConfigTabView(store: configStore)
        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.onHeightChanged = { [weak self] in
            guard let self else { return }
            self.view.layoutSubtreeIfNeeded()
            self.preferredContentSize = self.view.fittingSize
        }
        let insertIndex = max(0, contentStack.arrangedSubviews.count - 2)
        contentStack.insertArrangedSubview(tabView, at: insertIndex)
        tabView.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        contentStack.setCustomSpacing(4, after: tabView)
        configTabView = tabView
        return tabView
    }

    private func ensureAccessTabView() -> AccessTabView {
        if let existing = accessTabView { return existing }
        let tabView = AccessTabView(store: accessStore)
        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.onHeightChanged = { [weak self] in
            guard let self else { return }
            self.view.layoutSubtreeIfNeeded()
            self.preferredContentSize = self.view.fittingSize
        }
        let insertIndex = max(0, contentStack.arrangedSubviews.count - 2)
        contentStack.insertArrangedSubview(tabView, at: insertIndex)
        tabView.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        accessTabView = tabView
        return tabView
    }

    private func updateFooter() {
        refreshButton.isEnabled = !store.isRefreshing && !sessionStore.isRefreshing
        var footerParts: [String] = []
        if PowerAssertionManager.shared.isHolding {
            footerParts.append("Keeping Mac awake")
        }
        if let updated = store.lastUpdated {
            footerParts.append("Last quota success \(updated.formatted(date: .abbreviated, time: .shortened))")
        } else if store.lastAttempted != nil {
            footerParts.append("No successful quota refresh yet")
        } else if store.isRefreshing {
            footerParts.append("Updating…")
        }
        footerLabel.stringValue = footerParts.joined(separator: " · ")
    }

    private func blockedResetDate(for providerID: String) -> Date? {
        let provider: (any UsageProvider)?
        if let exact = store.providers.first(where: { $0.id == providerID }) {
            provider = exact
        } else if providerID == CodexAccountSelection.primaryID || providerID == CodexAccountSelection.secondaryID {
            let codexIDs = store.providers.map(\.id).filter {
                $0 == CodexAccountSelection.primaryID || $0 == CodexAccountSelection.secondaryID
            }
            let resolvedID = CodexAccountSelection.resolve(
                available: codexIDs,
                override: settings.selectedCodexAccountID,
                sessions: sessionStore.sessions
            )
            provider = store.providers.first(where: { $0.id == resolvedID })
        } else {
            provider = nil
        }
        guard let provider,
              let usage = store.state(for: provider).displayedUsage,
              usage.isBlocked else { return nil }
        let candidates: [Date?] = [
            usage.fiveHourReached ? usage.fiveHour?.resetsAt : nil,
            usage.weeklyReached ? usage.weekly?.resetsAt : nil,
            usage.monthlyReached ? usage.monthly?.resetsAt : nil,
        ]
        return candidates.compactMap { $0 }.filter { $0 > Date() }.max()
    }

    private func upcomingResetDate(for providerID: String) -> Date? {
        guard let provider = store.providers.first(where: { $0.id == providerID }),
              let usage = store.state(for: provider).displayedUsage else { return nil }
        let now = Date()
        let nearExhausted: [Date?] = [
            (usage.fiveHour?.usedPercent ?? 0) >= 95 ? usage.fiveHour?.resetsAt : nil,
            (usage.weekly?.usedPercent ?? 0) >= 95 ? usage.weekly?.resetsAt : nil,
            (usage.monthly?.usedPercent ?? 0) >= 95 ? usage.monthly?.resetsAt : nil,
        ]
        if let reset = nearExhausted.compactMap({ $0 }).filter({ $0 > now }).max() {
            return reset
        }
        let allWindows: [Date?] = [usage.fiveHour?.resetsAt, usage.weekly?.resetsAt, usage.monthly?.resetsAt]
        return allWindows.compactMap { $0 }.filter { $0 > now }.min()
    }

    final class ResumeTargetChoice: NSObject {
        enum Kind {
            case t3Thread(AgentSession, isSecondary: Bool)
            case t3NewThread(T3ProjectRecord)
            case sameThreadAs(UUID, String)
            case t3Webhook
            case codexSession(id: String, title: String, accountID: String)
            case customCodex
            case saved(ContinuationTarget, String)
        }
        let kind: Kind
        init(_ kind: Kind) { self.kind = kind }

        var searchKey: String? {
            switch kind {
            case let .t3Thread(session, isSecondary): "t3:\(isSecondary):\(session.id)"
            case let .codexSession(id, _, accountID): "codex:\(accountID):\(id)"
            case .customCodex: "custom"
            default: nil
            }
        }

        @MainActor
        @discardableResult
        func add(to popup: NSPopUpButton, title: String, at index: Int) -> NSMenuItem? {
            var label = title
            var suffix = 1
            while let existing = popup.item(withTitle: label) {
                if let searchKey, (existing.representedObject as? ResumeTargetChoice)?.searchKey == searchKey {
                    return existing
                }
                suffix += 1
                label = "\(title) [\(suffix)]"
            }
            popup.insertItem(withTitle: label, at: index)
            let item = popup.item(at: index)
            item?.representedObject = self
            return item
        }
    }

    @MainActor
    final class SessionResultsTable: NSTableView {
        var pickRow: ((Int) -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(visibleRect, cursor: .pointingHand)
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0 {
                pickRow?(selectedRow)
            } else {
                super.keyDown(with: event)
            }
        }

        override func mouseDown(with event: NSEvent) {
            pickRow?(row(at: convert(event.locationInWindow, from: nil)))
        }

    }

    typealias CodexSessionEntry = (id: String, title: String, updatedRaw: String, accountID: String, accountName: String)

    @MainActor
    final class PopupVisibilityHandler: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
        let popup: NSPopUpButton
        let tableView: NSTableView
        let resultsScroll: NSScrollView
        let searchField: NSSearchField
        let customIDField: NSTextField
        let stack: NSStackView
        let container: NSView
        typealias Result = (key: String, label: String, choice: ResumeTargetChoice)
        private let t3: [(text: String, result: Result)]
        private let codex: [(text: String, result: Result)]
        private var previousItem: NSMenuItem?
        private(set) var rows: [Result] = []

        var selectedChoice: ResumeTargetChoice? {
            return popup.selectedItem?.representedObject as? ResumeTargetChoice
        }

        init(
            popup: NSPopUpButton,
            tableView: NSTableView,
            resultsScroll: NSScrollView,
            searchField: NSSearchField,
            customIDField: NSTextField,
            stack: NSStackView,
            container: NSView,
            allT3: [(session: AgentSession, isSecondary: Bool)],
            allCodex: [CodexSessionEntry]
        ) {
            self.popup = popup
            self.tableView = tableView
            self.resultsScroll = resultsScroll
            self.searchField = searchField
            self.customIDField = customIDField
            self.stack = stack
            self.container = container
            previousItem = popup.selectedItem
            t3 = allT3.map { session, isSecondary in
                let source = isSecondary ? "Secondary T3" : "T3"
                let choice = ResumeTargetChoice(.t3Thread(session, isSecondary: isSecondary))
                return ("\(session.title) \(session.projectName) \(session.id)".lowercased(),
                        ("t3:\(isSecondary):\(session.id)", "\(source): \(session.title) (\(session.projectName))", choice))
            }
            codex = allCodex.map { session in
                let choice = ResumeTargetChoice(.codexSession(id: session.id, title: session.title, accountID: session.accountID))
                return ("\(session.title) \(session.id)".lowercased(),
                        ("codex:\(session.accountID):\(session.id)", "\(session.accountName): \(session.title)", choice))
            }
        }

        func rebuildResults() {
            let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            let limit = tokens.isEmpty ? 50 : 100
            var newRows: [Result] = []
            for source in [t3, codex] {
                var count = 0
                for entry in source where tokens.allSatisfy({ entry.text.contains($0) }) {
                    newRows.append(entry.result)
                    count += 1
                    if count == limit { break }
                }
            }

            newRows.append((
                key: "custom",
                label: "Custom Codex CLI session ID…",
                choice: ResumeTargetChoice(.customCodex)
            ))

            var seen = Set<String>()
            rows = newRows.filter { seen.insert($0.key).inserted }
            let counts = Dictionary(grouping: rows, by: \.label).mapValues(\.count)
            for index in rows.indices where counts[rows[index].label, default: 0] > 1 {
                let id = rows[index].key.split(separator: ":").last ?? ""
                rows[index].label = String(id.suffix(8)) + " · " + rows[index].label
            }
            tableView.deselectAll(nil)
            tableView.reloadData()
            if resultsScroll.isHidden {
                resultsScroll.isHidden = false
                resizeAlert()
            }
            tableView.scrollRowToVisible(0)
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let identifier = NSUserInterfaceItemIdentifier("ResumeTargetCell")
            let field = (tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField) ?? {
                let tf = NSTextField(labelWithString: "")
                tf.identifier = identifier
                tf.font = .systemFont(ofSize: 12)
                tf.lineBreakMode = .byTruncatingTail
                return tf
            }()
            field.toolTip = rows[row].label + " · " + rows[row].key
            field.stringValue = rows[row].label
            return field
        }

        // Read the visible row before AppKit can move focus or recycle table views.
        func pickResult(for event: NSEvent) -> Bool {
            guard event.type == .leftMouseDown, !resultsScroll.isHidden,
                  let window = tableView.window, event.window === window else { return false }
            let point = tableView.convert(event.locationInWindow, from: nil)
            guard tableView.visibleRect.contains(point) else { return false }
            return pickResult(at: tableView.row(at: point))
        }

        @discardableResult
        func pickResult(at index: Int) -> Bool {
            guard rows.indices.contains(index) else { return false }
            let picked = rows[index]
            let existing = popup.itemArray.first { item in
                (item.representedObject as? ResumeTargetChoice)?.searchKey == picked.key
            }
            guard let item = existing ?? picked.choice.add(to: popup, title: picked.label, at: 0) else { return false }
            searchField.abortEditing()
            searchField.stringValue = ""
            popup.select(item)
            didChooseTarget?(picked.choice)
            resultsScroll.isHidden = true
            selectionChanged()
            return true
        }

        func controlTextDidChange(_ obj: Notification) {
            rebuildResults()
        }

        var didChooseTarget: ((ResumeTargetChoice) -> Void)?
        var updateExtraFields: (() -> Void)?

        @objc func targetChanged() {
            // The recent sessions menu item opens the list without changing the destination.
            guard let choice = selectedChoice else {
                popup.select(previousItem)
                searchField.stringValue = ""
                rebuildResults()
                searchField.window?.makeFirstResponder(searchField)
                return
            }
            didChooseTarget?(choice)
            searchField.stringValue = ""
            resultsScroll.isHidden = true
            selectionChanged()
        }

        @objc func selectionChanged() {
            previousItem = popup.selectedItem
            let isCustom: Bool
            if let choice = selectedChoice {
                switch choice.kind {
                case .customCodex:
                    isCustom = true
                    customIDField.placeholderString = "Codex session UUID or exact name"
                case .t3Webhook:
                    isCustom = true
                    customIDField.placeholderString = "https://... (T3 Code webhook URL)"
                case .t3Thread, .t3NewThread, .sameThreadAs, .codexSession, .saved:
                    isCustom = false
                }
            } else {
                isCustom = false
            }
            customIDField.isHidden = !isCustom
            updateExtraFields?()
            resizeAlert()
        }

        private func resizeAlert() {
            guard container.window == nil else { return }
            container.layoutSubtreeIfNeeded()
            container.frame = NSRect(x: 0, y: 0, width: 320, height: stack.fittingSize.height)
        }
    }

    private struct CodexIndexStamp: Equatable {
        let path: String
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: Int64
        let inode: UInt64
    }

    private static var cachedCodexIndexStamp: CodexIndexStamp?
    private static var cachedCodexIndexEntries: [(id: String, title: String, updatedRaw: String)] = []

    static func loadRecentCodexSessions(
        from path: String = NSHomeDirectory() + "/.codex/session_index.jsonl",
        limit: Int? = nil,
        bypassCache: Bool = false
    ) -> [(id: String, title: String, updatedRaw: String)] {
        var st = stat()
        guard stat(path, &st) == 0 else { return [] }
        let stamp = CodexIndexStamp(
            path: path,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            size: st.st_size,
            inode: st.st_ino
        )
        if !bypassCache, cachedCodexIndexStamp == stamp {
            if let limit { return Array(cachedCodexIndexEntries.prefix(limit)) }
            return cachedCodexIndexEntries
        }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return [] }

        var byID: [String: (id: String, title: String, updatedRaw: String)] = [:]
        byID.reserveCapacity(512)
        for slice in data.split(separator: 0x0A) {
            guard let obj = try? JSONSerialization.jsonObject(with: slice) as? [String: Any],
                  let id = obj["id"] as? String,
                  let rawTitle = obj["thread_name"] as? String else { continue }
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let updatedRaw = (obj["updated_at"] as? String) ?? ""
            if let existing = byID[id], existing.updatedRaw >= updatedRaw { continue }
            byID[id] = (id: id, title: title, updatedRaw: updatedRaw)
        }

        let sorted = byID.values.sorted { $0.updatedRaw > $1.updatedRaw }

        if !bypassCache {
            cachedCodexIndexStamp = stamp
            cachedCodexIndexEntries = sorted
        }
        if let limit { return Array(sorted.prefix(limit)) }
        return sorted
    }

    @MainActor
    private final class BatchMessageEditor: NSObject {
        let picker = NSPopUpButton()
        let add = PointerButton(title: "Add Message", target: nil, action: nil)
        let remove = PointerButton(title: "Remove", target: nil, action: nil)
        let textView: NSTextView
        private var messages = ["", ""]
        private var index = 0
        private var isActive = false

        init(textView: NSTextView) {
            self.textView = textView
            super.init()
            picker.target = self
            picker.action = #selector(selectMessage)
            add.target = self
            add.action = #selector(addMessage)
            remove.target = self
            remove.action = #selector(removeMessage)
            refreshPicker()
        }

        func setActive(_ active: Bool) {
            guard active != isActive else { return }
            isActive = active
            if active {
                messages[0] = textView.string == ScheduledContinuation.defaultPrompt ? "" : textView.string
                index = 0
                showMessage()
            } else {
                messages[index] = textView.string
                textView.string = messages[0]
            }
        }

        func prompts() -> [String] {
            guard isActive else { return [textView.string] }
            messages[index] = textView.string
            return messages
        }

        @objc private func selectMessage() {
            messages[index] = textView.string
            index = picker.indexOfSelectedItem
            showMessage()
        }

        @objc private func addMessage() {
            messages[index] = textView.string
            messages.append("")
            index = messages.count - 1
            refreshPicker()
            showMessage()
            textView.window?.makeFirstResponder(textView)
        }

        @objc private func removeMessage() {
            guard messages.count > 2 else { return }
            messages.remove(at: index)
            index = min(index, messages.count - 1)
            refreshPicker()
            showMessage()
        }

        private func refreshPicker() {
            picker.removeAllItems()
            picker.addItems(withTitles: messages.indices.map { "Message \($0 + 1)" })
            remove.isEnabled = messages.count > 2
        }

        private func showMessage() {
            picker.selectItem(at: index)
            textView.string = messages[index]
            textView.undoManager?.removeAllActions(withTarget: textView)
        }
    }

    func presentScheduleResumeDialog(
        for provider: any UsageProvider, resetAt: Date, editing item: ScheduledContinuation? = nil,
        preview: (projects: [T3ProjectRecord], sessions: [CodexSessionEntry], render: (NSView) throws -> Void)? = nil
    ) async throws {
        let accountPopup = NSPopUpButton()
        let hasCodexOptions = provider is CodexProvider
        let accounts = hasCodexOptions && preview == nil
            ? store.providers.compactMap { $0 as? CodexProvider }.map { $0 as any UsageProvider }
            : [provider]
        for account in accounts {
            let email = preview == nil ? (account as? CodexProvider)?.identity?.email : nil
            accountPopup.addItem(withTitle: email.map { "\(account.displayName) · \($0)" } ?? account.displayName)
            accountPopup.lastItem?.representedObject = account.id
        }
        accountPopup.selectItem(at: accounts.firstIndex(where: { $0.id == provider.id }) ?? 0)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        let historySource = T3CodeSessionSource(recentWindow: 90 * 24 * 60 * 60)
        let secondaryHistory = T3CodeSessionSource(stateDatabasePath: CodexAccountSelection.secondaryT3Database,
                                                   recentWindow: historySource.recentWindow, isSecondary: true)
        let primaryThreads = preview == nil ? (try? await historySource.fetchSessions()) ?? [] : []
        let secondaryThreads = preview == nil && hasCodexOptions ? (try? await secondaryHistory.fetchSessions()) ?? [] : []
        let recentT3 = (primaryThreads.map { (session: $0, isSecondary: false) }
            + secondaryThreads.map { (session: $0, isSecondary: true) }).sorted {
            ($0.session.updatedAt ?? .distantPast) > ($1.session.updatedAt ?? .distantPast)
        }
        let recentCodex: [CodexSessionEntry] = preview?.sessions ?? accounts.compactMap { $0 as? CodexProvider }
            .flatMap { account in
                Self.loadRecentCodexSessions(from: (account.homeDirectory ?? CodexAuth.homeURL())
                    .appendingPathComponent("session_index.jsonl").path).map {
                        ($0.id, $0.title, $0.updatedRaw, account.id, account.displayName)
                    }
            }.sorted { $0.updatedRaw > $1.updatedRaw }
        let projects = preview?.projects ?? (T3CodeSessionSource.fetchProjects()
            + (hasCodexOptions ? T3CodeSessionSource.fetchSecondaryProjects() : []))
        let projectsByCheckout = Dictionary(grouping: projects.filter { $0.workspaceRoot != nil }) {
            SharedCheckout.canonical($0.workspaceRoot ?? "")
        }
        let sharedProjects = projectsByCheckout.filter { _, matches in
            matches.filter(\.isSecondary).count == 1 && matches.filter { !$0.isSecondary }.count == 1
        }
        let existingPending = preview == nil ? ContinuationStore.shared.pendingItems.filter { $0.id != item?.id } : []
        let parents = preview == nil ? ContinuationStore.shared.items.filter { candidate in
            candidate.id != item?.id && (candidate.status == .pending || candidate.id == item?.parentID)
        } : []

        func queuedTitle(_ entry: ScheduledContinuation) -> String {
            let firstLine = entry.prompt.split(whereSeparator: \.isNewline).first ?? ""
            return "\(firstLine.prefix(45)) · \(entry.sessionTitle) [\(entry.id.uuidString.prefix(8))]"
        }

        let searchField = NSSearchField()
        searchField.placeholderString = "Search T3 or Codex chats…"
        searchField.sendsSearchStringImmediately = true
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let targetPopup = NSPopUpButton()
        targetPopup.translatesAutoresizingMaskIntoConstraints = false
        for project in projects where !project.isSecondary {
            guard let root = project.workspaceRoot,
                  sharedProjects[SharedCheckout.canonical(root)] != nil else { continue }
            ResumeTargetChoice(.t3NewThread(project)).add(
                to: targetPopup, title: "Shared checkout: \(project.title)", at: targetPopup.numberOfItems)
        }
        for pending in existingPending {
            targetPopup.addItem(withTitle: "Same thread as: \(queuedTitle(pending))")
            targetPopup.lastItem?.representedObject = ResumeTargetChoice(.sameThreadAs(pending.id, pending.sessionTitle))
        }
        if !recentT3.isEmpty || !recentCodex.isEmpty {
            targetPopup.insertItem(withTitle: "Recent sessions…", at: 0)
            if targetPopup.numberOfItems > 1 { targetPopup.selectItem(at: 1) }
        }
        targetPopup.addItem(withTitle: "T3 Code Webhook URL…")
        targetPopup.lastItem?.representedObject = ResumeTargetChoice(.t3Webhook)
        targetPopup.addItem(withTitle: "Custom Codex CLI session ID…")
        targetPopup.lastItem?.representedObject = ResumeTargetChoice(.customCodex)

        if let item {
            switch item.target {
            case .t3Webhook:
                targetPopup.selectItem(withTitle: "T3 Code Webhook URL…")
            case .codexSession:
                targetPopup.selectItem(withTitle: "Custom Codex CLI session ID…")
            default:
                targetPopup.insertItem(withTitle: "Current: \(item.sessionTitle)", at: 0)
                targetPopup.item(at: 0)?.representedObject = ResumeTargetChoice(.saved(item.target, item.sessionTitle))
                targetPopup.selectItem(at: 0)
            }
        }

        if targetPopup.selectedItem?.representedObject == nil {
            if let (session, isSecondary) = recentT3.first {
                let source = isSecondary ? "Secondary T3" : "T3"
                targetPopup.select(ResumeTargetChoice(.t3Thread(session, isSecondary: isSecondary)).add(to: targetPopup,
                    title: "\(source): \(session.title) (\(session.projectName))", at: 1))
            } else if let session = recentCodex.first {
                targetPopup.select(ResumeTargetChoice(.codexSession(id: session.id, title: session.title, accountID: session.accountID))
                    .add(to: targetPopup, title: "\(session.accountName): \(session.title)", at: 1))
            }
        }
        let tableView = SessionResultsTable()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Target"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 22
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.allowsEmptySelection = true

        let resultsScroll = NSScrollView()
        resultsScroll.documentView = tableView
        resultsScroll.hasVerticalScroller = true
        resultsScroll.autohidesScrollers = true
        resultsScroll.borderType = .bezelBorder
        resultsScroll.translatesAutoresizingMaskIntoConstraints = false
        resultsScroll.isHidden = true

        let customIDField = NSTextField(string: "")
        customIDField.placeholderString = "Codex session UUID or exact name"
        customIDField.translatesAutoresizingMaskIntoConstraints = false
        customIDField.isHidden = !(recentT3.isEmpty && recentCodex.isEmpty)

        if let item {
            switch item.target {
            case let .t3Webhook(url): customIDField.stringValue = url
            case let .codexSession(id): customIDField.stringValue = id
            default: break
            }
        }

        let modelPopup = NSPopUpButton()
        modelPopup.translatesAutoresizingMaskIntoConstraints = false
        let modelChoices: [(label: String, value: String)] = [
            ("GPT-6.3-Astra", "gpt-6.3-astra"),
            ("GPT-6.2-Sol", "gpt-6.2-sol"),
            ("GPT-6-Luna", "gpt-6-luna"),
        ]
        for choice in modelChoices {
            modelPopup.addItem(withTitle: choice.label)
            modelPopup.lastItem?.representedObject = choice.value
        }

        let thinkingPopup = NSPopUpButton()
        thinkingPopup.translatesAutoresizingMaskIntoConstraints = false
        let thinkingChoices: [(label: String, value: String)] = [
            ("Low", "low"),
            ("Medium", "medium"),
            ("High", "high"),
            ("XHigh", "xhigh"),
        ]
        for choice in thinkingChoices {
            thinkingPopup.addItem(withTitle: choice.label)
            thinkingPopup.lastItem?.representedObject = choice.value
        }

        for (popup, value) in [(modelPopup, item?.model ?? "gpt-6.2-sol"),
                               (thinkingPopup, item?.thinkingLevel ?? "low")] {
            if let index = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == value }) {
                popup.selectItem(at: index)
            } else {
                popup.addItem(withTitle: value)
                popup.lastItem?.representedObject = value
                popup.select(popup.lastItem)
            }
        }

        let promptScroll = NSScrollView()
        let promptTextView = ScheduleTextView(frame: NSRect(x: 0, y: 0, width: 312, height: 160))
        promptScroll.documentView = promptTextView
        promptTextView.string = item?.prompt ?? ScheduledContinuation.defaultPrompt
        promptTextView.font = .systemFont(ofSize: 13)
        promptTextView.isEditable = true
        promptTextView.isSelectable = true
        promptTextView.allowsUndo = true
        promptTextView.isRichText = false
        promptTextView.isAutomaticQuoteSubstitutionEnabled = false
        promptTextView.isAutomaticDashSubstitutionEnabled = false
        promptTextView.textContainerInset = NSSize(width: 4, height: 6)
        promptTextView.minSize = NSSize(width: 0, height: 64)
        promptTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        promptTextView.isVerticallyResizable = true
        promptTextView.isHorizontallyResizable = false
        promptTextView.autoresizingMask = [.width]
        promptTextView.textContainer?.widthTracksTextView = true
        promptTextView.textContainer?.containerSize = NSSize(width: 312, height: CGFloat.greatestFiniteMagnitude)

        promptScroll.hasVerticalScroller = true
        promptScroll.autohidesScrollers = true
        promptScroll.borderType = .bezelBorder
        promptScroll.translatesAutoresizingMaskIntoConstraints = false
        promptScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true

        let batchCheckbox = PointerButton(checkboxWithTitle: "Batch schedule messages", target: nil, action: nil)
        batchCheckbox.isHidden = true
        let batchEditor = BatchMessageEditor(textView: promptTextView)
        let batchControls = NSStackView(views: [batchEditor.picker, batchEditor.add, batchEditor.remove])
        batchControls.spacing = 6
        batchControls.isHidden = true

        let repeatCheckbox = PointerButton(checkboxWithTitle: "Retry on reset if the run hits its usage limit", target: nil, action: nil)
        repeatCheckbox.state = item?.repeatOnReset == true ? .on : .off
        repeatCheckbox.translatesAutoresizingMaskIntoConstraints = false

        let triggerPopup = NSPopUpButton()
        triggerPopup.translatesAutoresizingMaskIntoConstraints = false
        triggerPopup.addItem(withTitle: "As soon as quota is available")
        triggerPopup.addItem(withTitle: "At specific time")
        if !parents.isEmpty {
            triggerPopup.addItem(withTitle: "After queued message")
        }

        triggerPopup.addItem(withTitle: "At or after time, with available quota")
        triggerPopup.lastItem?.tag = 3
        let datePicker = NSDatePicker()
        datePicker.datePickerElements = [.yearMonthDay, .hourMinute]
        datePicker.dateValue = resetAt
        datePicker.translatesAutoresizingMaskIntoConstraints = false
        datePicker.isHidden = true

        let parentPopup = NSPopUpButton()
        parentPopup.translatesAutoresizingMaskIntoConstraints = false
        for pending in parents {
            parentPopup.addItem(withTitle: "After: \(queuedTitle(pending))")
            parentPopup.lastItem?.representedObject = pending.id as AnyObject
        }
        parentPopup.isHidden = true

        let conditionPopup = NSPopUpButton()
        conditionPopup.translatesAutoresizingMaskIntoConstraints = false
        for cond in DependencyCondition.allCases {
            conditionPopup.addItem(withTitle: cond.displayName)
            conditionPopup.lastItem?.representedObject = cond.rawValue as AnyObject
        }
        conditionPopup.isHidden = true

        @MainActor
        final class TriggerVisibilityHandler: NSObject {
            let triggerPopup: NSPopUpButton
            let datePicker: NSDatePicker
            let parentPopup: NSPopUpButton
            let conditionPopup: NSPopUpButton
            let hasPending: Bool
            var resize: (() -> Void)?

            init(
                triggerPopup: NSPopUpButton,
                datePicker: NSDatePicker,
                parentPopup: NSPopUpButton,
                conditionPopup: NSPopUpButton,
                hasPending: Bool
            ) {
                self.triggerPopup = triggerPopup
                self.datePicker = datePicker
                self.parentPopup = parentPopup
                self.conditionPopup = conditionPopup
                self.hasPending = hasPending
            }

            @objc func triggerChanged() {
                let idx = triggerPopup.indexOfSelectedItem
                datePicker.isHidden = (idx != 1 && triggerPopup.selectedTag() != 3)
                let showAfter = hasPending && (idx == 2)
                parentPopup.isHidden = !showAfter
                conditionPopup.isHidden = !showAfter
                resize?()
            }
        }

        let triggerHandler = TriggerVisibilityHandler(
            triggerPopup: triggerPopup,
            datePicker: datePicker,
            parentPopup: parentPopup,
            conditionPopup: conditionPopup,
            hasPending: !parents.isEmpty
        )
        triggerPopup.target = triggerHandler
        triggerPopup.action = #selector(TriggerVisibilityHandler.triggerChanged)

        if let item {
            switch item.trigger {
            case .onQuotaReset: break
            case let .atTime(date, wait):
                if wait { triggerPopup.selectItem(withTag: 3) } else { triggerPopup.selectItem(at: 1) }
                datePicker.dateValue = date
            case let .afterItem(parentID, condition, _):
                triggerPopup.selectItem(at: 2)
                parentPopup.selectItem(at: parentPopup.itemArray.firstIndex {
                    $0.representedObject as? UUID == parentID
                } ?? -1)
                conditionPopup.selectItem(at: DependencyCondition.allCases.firstIndex(of: condition) ?? 0)
            }
        }

        stack.addArrangedSubview(NSTextField(labelWithString: "Account"))
        stack.addArrangedSubview(accountPopup)
        stack.addArrangedSubview(NSTextField(labelWithString: "Target thread / session"))
        stack.addArrangedSubview(targetPopup)
        stack.addArrangedSubview(searchField)
        stack.addArrangedSubview(resultsScroll)
        stack.addArrangedSubview(customIDField)
        stack.addArrangedSubview(NSTextField(labelWithString: "When to send"))
        stack.addArrangedSubview(triggerPopup)
        stack.addArrangedSubview(datePicker)
        if !parents.isEmpty {
            stack.addArrangedSubview(parentPopup)
            stack.addArrangedSubview(conditionPopup)
        }
        modelPopup.isHidden = !hasCodexOptions
        thinkingPopup.isHidden = !hasCodexOptions
        let modelLabel = NSTextField(labelWithString: "Model")
        modelLabel.isHidden = !hasCodexOptions
        let thinkingLabel = NSTextField(labelWithString: "Thinking level")
        thinkingLabel.isHidden = !hasCodexOptions
        stack.addArrangedSubview(modelLabel)
        stack.addArrangedSubview(modelPopup)
        stack.addArrangedSubview(thinkingLabel)
        stack.addArrangedSubview(thinkingPopup)
        stack.addArrangedSubview(NSTextField(labelWithString: "Message"))
        stack.addArrangedSubview(batchCheckbox)
        stack.addArrangedSubview(batchControls)
        stack.addArrangedSubview(promptScroll)
        stack.addArrangedSubview(repeatCheckbox)

        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            accountPopup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            targetPopup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            searchField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            customIDField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            triggerPopup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            datePicker.widthAnchor.constraint(equalTo: stack.widthAnchor),
            modelPopup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            thinkingPopup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            promptScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            resultsScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            resultsScroll.heightAnchor.constraint(equalToConstant: 140),
        ])
        let handler = PopupVisibilityHandler(
            popup: targetPopup,
            tableView: tableView,
            resultsScroll: resultsScroll,
            searchField: searchField,
            customIDField: customIDField,
            stack: stack,
            container: container,
            allT3: recentT3,
            allCodex: recentCodex
        )
        searchField.delegate = handler
        targetPopup.target = handler
        targetPopup.action = #selector(PopupVisibilityHandler.targetChanged)
        tableView.dataSource = handler
        tableView.delegate = handler
        tableView.pickRow = { [weak handler] row in handler?.pickResult(at: row) }
        handler.didChooseTarget = { choice in
            let accountID: String?
            switch choice.kind {
            case let .codexSession(_, _, id): accountID = id
            case let .t3Thread(session, isSecondary):
                accountID = isSecondary ? CodexAccountSelection.secondaryID
                    : CodexAccountSelection.accountID(forInstance: session.providerID)
            default: accountID = nil
            }
            if let accountID, let index = accounts.firstIndex(where: { $0.id == accountID }) {
                accountPopup.selectItem(at: index)
            }
        }
        if item == nil, let choice = handler.selectedChoice { handler.didChooseTarget?(choice) }
        handler.updateExtraFields = { [weak handler] in
            var newProject = false
            if case .t3NewThread? = handler?.selectedChoice?.kind { newProject = true }
            batchCheckbox.isHidden = item != nil || !newProject
            batchControls.isHidden = batchCheckbox.isHidden || batchCheckbox.state != .on
            batchEditor.setActive(!batchControls.isHidden)
        }
        batchCheckbox.target = handler
        batchCheckbox.action = #selector(PopupVisibilityHandler.selectionChanged)
        triggerHandler.resize = { [weak handler] in handler?.selectionChanged() }
        if let preview {
            batchCheckbox.state = item == nil ? .on : .off
            triggerHandler.triggerChanged()
            if !preview.sessions.isEmpty { handler.rebuildResults() }
            try preview.render(container)
            return
        }
        triggerHandler.triggerChanged()

        let composer = ScheduleComposer()
        NSApp.activate(ignoringOtherApps: true)
        composer.configure(form: container, editor: promptTextView, editing: item != nil)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { event in
            guard event.window === composer.window else { return event }
            if event.type == .keyDown, event.modifierFlags.contains(.command),
               event.charactersIgnoringModifiers?.lowercased() == "w" {
                composer.window.performClose(nil)
                return nil
            }
            return handler.pickResult(for: event) ? nil : event
        }
        var savedPrompts: [String] = []
        defer {
            if let monitor { NSEvent.removeMonitor(monitor) }
            composer.close(keeping: savedPrompts)
            withExtendedLifetime(triggerHandler) {}
        }
        while await composer.confirm() {
            do {
                guard let choice = handler.selectedChoice,
                      let accountID = accountPopup.selectedItem?.representedObject as? String else {
                    throw ScheduleFormError("Choose an account and a target.")
                }

                let target: ContinuationTarget
                let title: String
                var checkout: SharedCheckout?
                let custom = customIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let secondary = accountID == CodexAccountSelection.secondaryID
                switch choice.kind {
                case let .saved(savedTarget, savedTitle):
                    if let item, item.sharedCheckout != nil, item.providerID != accountID {
                        throw ScheduleFormError("Choose the shared checkout again to change accounts.")
                    }
                    checkout = item?.sharedCheckout
                    (target, title) = (savedTarget, savedTitle)
                case let .t3NewThread(project):
                    let match = project.workspaceRoot.flatMap {
                        sharedProjects[SharedCheckout.canonical($0)]?.first { $0.isSecondary == secondary }
                    }
                    guard let project = match else {
                        throw ScheduleFormError("Choose a project in the selected account’s T3 environment.")
                    }
                    checkout = try SharedCheckout.bind(projectID: project.id, providerID: accountID)
                    (target, title) = (.t3NewThread(projectID: project.id, projectName: project.title),
                                       checkout.map { "\(project.title) · \($0.branch)" } ?? "New thread (\(project.title))")
                case let .sameThreadAs(parentID, parentTitle):
                    (target, title) = (.sameThreadAs(parentItemID: parentID), "Same thread: \(parentTitle)")
                case let .t3Thread(session, isSecondary):
                    guard isSecondary == secondary else {
                        throw ScheduleFormError("Choose a thread in the selected account’s T3 environment.")
                    }
                    (target, title) = (.t3Thread(id: session.id), session.title)
                case let .codexSession(id, name, sessionAccountID):
                    guard sessionAccountID == accountID else {
                        throw ScheduleFormError("Select the account used by this session.")
                    }
                    (target, title) = (.codexSession(id: id), name)
                case .t3Webhook:
                    guard let url = URL(string: custom), ["http", "https"].contains(url.scheme?.lowercased()),
                          url.host != nil else { throw ScheduleFormError("Enter an HTTP or HTTPS webhook URL.") }
                    (target, title) = (.t3Webhook(url: custom), "T3 Webhook")
                case .customCodex:
                    guard hasCodexOptions else { throw ScheduleFormError("Choose a Codex account to schedule a Codex CLI session.") }
                    guard !custom.isEmpty else { throw ScheduleFormError("Enter a Codex session ID or name.") }
                    if let item, item.target == .codexSession(id: custom), item.providerID != accountID {
                        throw ScheduleFormError("Select the original account or pick a session in the new account.")
                    }
                    (target, title) = (.codexSession(id: custom), recentCodex.first { $0.id == custom && $0.accountID == accountID }?.title
                                       ?? (item?.target == .codexSession(id: custom) ? item?.sessionTitle : nil) ?? custom)
                }

                let selectedThread: AgentSession?
                if case let .t3Thread(session, _) = choice.kind {
                    selectedThread = session
                } else {
                    selectedThread = recentT3.first { $0.isSecondary == secondary && $0.session.id == target.sessionID }?.session
                }
                if case .t3Thread = target, let session = selectedThread {
                    let threadAccount = CodexAccountSelection.accountID(forInstance: session.providerID)
                    if threadAccount != nil || CodexAccountSelection.home(for: accountID) != nil,
                       threadAccount != accountID {
                        throw ScheduleFormError("Select the account used by this thread.")
                    }
                }
                if case let .sameThreadAs(parentID) = target,
                   let parent = ContinuationStore.shared.items.first(where: { $0.id == parentID }),
                   parent.providerID != accountID {
                    throw ScheduleFormError("Select the account used by the parent thread.")
                }

                if case .t3NewThread = target, !secondary, CodexAccountSelection.home(for: accountID) != nil,
                   CodexAccountSelection.t3Instances(for: accountID).isEmpty {
                    throw ScheduleFormError("Set up an enabled T3 Code provider for this Codex home before scheduling a new thread.")
                }

                let binding = try CodexAccountSelection.secondaryT3Binding(for: accountID, target: target)
                if let binding {
                    if case let .t3NewThread(id, _, _, _, _) = target,
                       !projects.contains(where: { $0.id == id && $0.isSecondary }) {
                        throw ScheduleFormError("Choose a project in the secondary T3 environment.")
                    }
                    if case let .sameThreadAs(id) = target,
                       !ContinuationStore.shared.items.contains(where: {
                           $0.id == id && $0.t3EnvironmentID == binding.id && $0.codexIdentity == binding.identity
                       }) {
                        throw ScheduleFormError("Choose a parent scheduled for this secondary T3 environment.")
                    }
                }

                let quotaReset: Date
                if accountID == provider.id, case let .onQuotaReset(savedReset, _)? = item?.trigger {
                    quotaReset = savedReset
                } else {
                    quotaReset = blockedResetDate(for: accountID) ?? upcomingResetDate(for: accountID)
                        ?? Date().addingTimeInterval(3600)
                }
                let selectedTrigger: ScheduleTrigger
                switch triggerPopup.selectedTag() == 3 ? 3 : triggerPopup.indexOfSelectedItem {
                case 1, 3:
                    let waitForQuota = triggerPopup.selectedTag() == 3
                    selectedTrigger = .atTime(datePicker.dateValue, waitForQuota: waitForQuota)
                case 2:
                    guard let parentID = parentPopup.selectedItem?.representedObject as? UUID else {
                        throw ScheduleFormError("Choose a queued message to wait for.")
                    }
                    let raw = conditionPopup.selectedItem?.representedObject as? String
                    let condition = raw.flatMap(DependencyCondition.init(rawValue:)) ?? .threadCompleted
                    let delay = if case let .afterItem(_, _, seconds)? = item?.trigger { seconds } else { 0.0 }
                    selectedTrigger = .afterItem(parentID: parentID, condition: condition, delaySeconds: delay)
                default:
                    selectedTrigger = .onQuotaReset(resetsAt: quotaReset,
                        bufferSeconds: item?.bufferSeconds ?? ScheduledContinuation.defaultBufferSeconds)
                }

                let prompts = batchEditor.prompts()
                if case .t3Webhook = target, prompts.contains(where: { $0.contains(ScheduleComposer.attachmentRoot.path) }) {
                    throw ScheduleFormError("Local attachments require a local T3 or Codex session.")
                }
                if !batchControls.isHidden,
                   prompts.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    throw ScheduleFormError("Enter text for each batch message.")
                }
                let entries = prompts.map { rawPrompt in
                    let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    var entry = ScheduledContinuation(
                        id: item?.id ?? UUID(), providerID: accountID,
                        codexIdentity: binding?.identity ?? CodexAccountSelection.identityKey(for: accountID),
                        t3EnvironmentID: binding?.id ?? CodexAccountSelection.primaryEnvironment(for: accountID, target: target),
                        target: target, sessionTitle: title,
                        prompt: prompt.isEmpty ? ScheduledContinuation.defaultPrompt : prompt,
                        model: hasCodexOptions ? modelPopup.selectedItem?.representedObject as? String : item?.model,
                        thinkingLevel: hasCodexOptions ? thinkingPopup.selectedItem?.representedObject as? String : item?.thinkingLevel,
                        repeatOnReset: repeatCheckbox.state == .on,
                        scheduledFor: selectedTrigger.scheduledDate ?? item?.scheduledFor ?? quotaReset,
                        bufferSeconds: item?.bufferSeconds ?? ScheduledContinuation.defaultBufferSeconds,
                        trigger: selectedTrigger, cancelOnParentFailure: item?.cancelOnParentFailure ?? true,
                        isPaused: item?.isPaused ?? false, createdAt: item?.createdAt ?? Date()
                    )
                    entry.sharedCheckout = checkout
                    return entry
                }
                try ContinuationStore.shared.saveScheduledMessages(entries, editing: item?.id)
                savedPrompts = prompts
                return
            } catch {
                NSAlert(error: error).beginSheetModal(for: composer.window)
            }
        }
    }

    private struct ScheduleFormError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private func handleToggleContinuation(for session: AgentSession) {
        if let pending = ContinuationStore.shared.pendingContinuation(for: session.id) {
            ContinuationStore.shared.cancel(id: pending.id)
            return
        }
        guard let resetAt = blockedResetDate(for: session.providerID) else { return }
        ContinuationStore.shared.schedule(
            providerID: session.providerID,
            target: .t3Thread(id: session.id),
            sessionTitle: session.title,
            resetsAt: resetAt
        )
    }

    private func handleSessionSelect(_ session: AgentSession) {
        if let onSelectSession {
            onSelectSession(session)
            return
        }
        if let url = session.openURL {
            T3CodeApp.open(url)
        }
        view.window?.close()
    }

    private func makeIconButton(symbol: String, tooltip: String, keyEquivalent: String, action: Selector) -> NSButton {
        let button = PointerButton()
        configureIconButton(button, symbol: symbol, tooltip: tooltip, keyEquivalent: keyEquivalent, action: action)
        return button
    }

    private func configureIconButton(_ button: NSButton, symbol: String, tooltip: String, keyEquivalent: String, action: Selector) {
        button.image = Self.headerSymbolImage(symbol, accessibilityDescription: tooltip)
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.isBordered = false
        button.bezelStyle = .inline
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = action
        button.toolTip = tooltip
        button.keyEquivalent = keyEquivalent
        button.keyEquivalentModifierMask = .command
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 24),
            button.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    /// SF Symbols keep their own alignment-rect insets, so raw `gearshape` / `arrow.clockwise`
    /// images sit on different optical midYs inside identically sized buttons. Redraw each
    /// symbol into a fixed square centered on its *visible ink* bounds so the header icons
    /// share a centerline in captures (alignment-rect centering alone left ~1.5px drift).
    private static func headerSymbolImage(_ symbolName: String, accessibilityDescription: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(config) else { return nil }

        let inkBounds = visibleInkBounds(of: symbol) ?? CGRect(origin: .zero, size: symbol.size)
        let canvas = NSSize(width: 24, height: 24)
        let image = NSImage(size: canvas, flipped: false) { bounds in
            let origin = NSPoint(
                x: bounds.midX - inkBounds.midX,
                y: bounds.midY - inkBounds.midY
            )
            symbol.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }

    /// Point-space bounding box of non-transparent pixels in `symbol`, or nil if empty.
    private static func visibleInkBounds(of symbol: NSImage) -> CGRect? {
        let scale: CGFloat = 2
        let pixelWidth = max(1, Int(ceil(symbol.size.width * scale)))
        let pixelHeight = max(1, Int(ceil(symbol.size.height * scale)))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        rep.size = symbol.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        symbol.draw(
            in: NSRect(origin: .zero, size: symbol.size),
            from: .zero,
            operation: .copy,
            fraction: 1
        )
        NSGraphicsContext.restoreGraphicsState()

        var minX = pixelWidth
        var minY = pixelHeight
        var maxX = -1
        var maxY = -1
        for y in 0..<pixelHeight {
            for x in 0..<pixelWidth {
                // Alpha threshold ignores faint antialias fringe so bbox centers stay stable.
                if rep.colorAt(x: x, y: y)?.alphaComponent ?? 0 > 0.2 {
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }

        // NSBitmapImageRep is top-down; convert to AppKit bottom-left point space.
        let top = CGFloat(minY) / scale
        let bottom = CGFloat(maxY + 1) / scale
        return CGRect(
            x: CGFloat(minX) / scale,
            y: symbol.size.height - bottom,
            width: CGFloat(maxX - minX + 1) / scale,
            height: bottom - top
        )
    }

    @objc private func handleSettings() {
        onOpenSettings()
    }

    @objc private func handleRefresh() {
        Task {
            await store.refresh(force: true)
            await sessionStore.refresh(force: true)
        }
    }

    @objc private func handleQuit() {
        NSApplication.shared.terminate(nil)
    }
}

class PointerButton: NSButton {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
