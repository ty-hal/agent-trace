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
    private let onOpenSettings: () -> Void
    private let onSelectSession: ((AgentSession) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var activeTab: MenuTab
    private var lastLaidOutTab: MenuTab?

    private let contentStack = NSStackView()
    private let tabControl = NSSegmentedControl(labels: ["Usage", "Config", "Access"], trackingMode: .selectOne, target: nil, action: nil)
    private let sessionsContainer = NSStackView()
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
        onOpenSettings: @escaping () -> Void = {},
        onSelectSession: ((AgentSession) -> Void)? = nil
    ) {
        self.store = store
        self.sessionStore = sessionStore ?? .shared
        self.configStore = configStore ?? .shared
        self.accessStore = accessStore ?? .shared
        self.settings = settings ?? .shared
        self.activeTab = initialTab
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
        let root = NSView()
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
        let divider = NSBox()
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
        contentStack.addArrangedSubview(sessionsContainer)
        contentStack.addArrangedSubview(cardsContainer)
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
            sessionsContainer.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            cardsContainer.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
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

        if isUsage && settings.sessionMonitoringEnabled {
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
            list.widthAnchor.constraint(equalTo: sessionsContainer.widthAnchor).isActive = true
            sessionsContainer.isHidden = false
        } else {
            sessionsContainer.isHidden = true
        }

        cardsContainer.isHidden = !isUsage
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
                let allCodexIDs = visibleProviders.map(\.id).filter {
                    $0 == CodexAccountSelection.primaryID || $0 == CodexAccountSelection.secondaryID
                }
                // The same login in two homes is one account: keep the first (the live ~/.codex).
                var seenAccounts = Set<String>()
                let codexAccounts = visibleProviders.filter { provider in
                    guard allCodexIDs.contains(provider.id) else { return false }
                    guard let accountID = (provider as? CodexProvider)?.identity?.accountID else { return true }
                    return seenAccounts.insert(accountID).inserted
                }
                let codexIDs = codexAccounts.map(\.id)
                let selectedCodexID = allCodexIDs.count > 1
                    ? CodexAccountSelection.resolve(
                        available: codexIDs, override: settings.selectedCodexAccountID, sessions: sessionStore.sessions)
                    : nil
                for provider in visibleProviders {
                    if let selectedCodexID, allCodexIDs.contains(provider.id), provider.id != selectedCodexID {
                        continue
                    }
                    let isCodexGroup = selectedCodexID != nil && provider.id == selectedCodexID
                    let resetAt = self.blockedResetDate(for: provider.id)
                    let pendingResumes = ContinuationStore.shared.pendingItems.filter {
                        $0.providerID == provider.id
                    }
                    let card = ProviderCardView(
                        provider: provider,
                        state: store.state(for: provider),
                        showResetCountdown: settings.showResetCountdown,
                        accounts: isCodexGroup ? codexAccounts : [],
                        onSelectAccount: { [weak self] id in
                            self?.settings.selectedCodexAccountID = id
                        },
                        pendingResumes: pendingResumes,
                        onScheduleResume: { [weak self] in
                            guard let self else { return }
                            let targetReset = resetAt ?? self.upcomingResetDate(for: provider.id) ?? Date().addingTimeInterval(3600)
                            self.presentScheduleResumeDialog(for: provider, resetAt: targetReset)
                        },
                        onCancelResume: { id in
                            ContinuationStore.shared.cancel(id: id)
                        }
                    )
                    cardsContainer.addArrangedSubview(card)
                    card.widthAnchor.constraint(equalTo: cardsContainer.widthAnchor).isActive = true
                }
            }
        }

        updateFooter()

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

    private final class ResumeTargetChoice: NSObject {
        enum Kind {
            case t3Thread(AgentSession)
            case t3NewThread(T3ProjectRecord)
            case sameThreadAs(UUID, String)
            case t3Webhook
            case codexSession(id: String, title: String)
            case customCodex
        }
        let kind: Kind
        init(_ kind: Kind) { self.kind = kind }
    }

    @MainActor
    private final class PopupVisibilityHandler: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
        let popup: NSPopUpButton
        let tableView: NSTableView
        let resultsScroll: NSScrollView
        let searchField: NSSearchField
        let customIDField: NSTextField
        let stack: NSStackView
        let container: NSView
        let alert: NSAlert
        let allT3: [AgentSession]
        let allCodex: [(id: String, title: String, updatedRaw: String)]

        private(set) var rows: [(key: String, label: String, choice: ResumeTargetChoice)] = []

        var isSearching: Bool {
            searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
        }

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
            alert: NSAlert,
            allT3: [AgentSession],
            allCodex: [(id: String, title: String, updatedRaw: String)]
        ) {
            self.popup = popup
            self.tableView = tableView
            self.resultsScroll = resultsScroll
            self.searchField = searchField
            self.customIDField = customIDField
            self.stack = stack
            self.container = container
            self.alert = alert
            self.allT3 = allT3
            self.allCodex = allCodex
        }

        func rebuildResults() {
            let trimmed = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count < 2 {
                resultsScroll.isHidden = true
                return
            }

            let query = trimmed.lowercased()
            let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
            func matches(_ fields: [String]) -> Bool {
                guard !tokens.isEmpty else { return true }
                let haystack = fields.joined(separator: " ").lowercased()
                return tokens.allSatisfy { haystack.contains($0) }
            }

            var newRows: [(key: String, label: String, choice: ResumeTargetChoice)] = []
            let filteredT3 = allT3.filter { matches([$0.title, $0.projectName, $0.id]) }
            for session in filteredT3.prefix(30) {
                newRows.append((
                    key: "t3:\(session.id)",
                    label: "T3: \(session.title) (\(session.projectName))",
                    choice: ResumeTargetChoice(.t3Thread(session))
                ))
            }

            let filteredCodex = allCodex.filter { matches([$0.title, $0.id]) }
            for session in filteredCodex.prefix(30) {
                newRows.append((
                    key: "codex:\(session.id)",
                    label: "Codex: \(session.title)",
                    choice: ResumeTargetChoice(.codexSession(id: session.id, title: session.title))
                ))
            }

            newRows.append((
                key: "custom",
                label: "Custom Codex CLI session ID…",
                choice: ResumeTargetChoice(.customCodex)
            ))

            rows = newRows
            tableView.reloadData()
            resultsScroll.isHidden = rows.isEmpty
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
            field.stringValue = rows[row].label
            return field
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            let idx = tableView.selectedRow
            guard idx >= 0, idx < rows.count else { return }
            let picked = rows[idx]
            // Select or insert the picked item into the dropdown and dismiss the overlay.
            if let existing = popup.itemArray.first(where: { $0.title == picked.label }) {
                popup.select(existing)
            } else {
                popup.insertItem(withTitle: picked.label, at: 0)
                popup.item(at: 0)?.representedObject = picked.choice
                popup.selectItem(at: 0)
            }
            searchField.stringValue = ""
            resultsScroll.isHidden = true
            selectionChanged()
        }

        func controlTextDidChange(_ obj: Notification) {
            rebuildResults()
        }

        @objc func selectionChanged() {
            let isCustom: Bool
            if let choice = selectedChoice {
                switch choice.kind {
                case .customCodex:
                    isCustom = true
                    customIDField.placeholderString = "Codex session UUID or exact name"
                case .t3Webhook:
                    isCustom = true
                    customIDField.placeholderString = "https://... (T3 Code webhook URL)"
                case .t3Thread, .t3NewThread, .sameThreadAs, .codexSession:
                    isCustom = false
                }
            } else {
                isCustom = false
            }
            customIDField.isHidden = !isCustom
            container.layoutSubtreeIfNeeded()
            container.frame = NSRect(x: 0, y: 0, width: 320, height: stack.fittingSize.height)
            alert.layout()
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

    private func presentScheduleResumeDialog(for provider: any UsageProvider, resetAt: Date) {
        let alert = NSAlert()
        alert.messageText = "Schedule Resume for \(provider.displayName)"
        let formatted = resetAt.formatted(date: .abbreviated, time: .shortened)
        alert.informativeText = "Sends after \(formatted) once usage resets."
        alert.addButton(withTitle: "Schedule")
        alert.addButton(withTitle: "Cancel")

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        let recentT3 = sessionStore.sessions
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        let recentCodex = Self.loadRecentCodexSessions(limit: nil)
        let projects = T3CodeSessionSource.fetchProjects()
        let existingPending = ContinuationStore.shared.pendingItems

        let searchField = NSSearchField()
        searchField.placeholderString = "Search T3 or Codex chats…"
        searchField.sendsSearchStringImmediately = true
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let targetPopup = NSPopUpButton()
        targetPopup.translatesAutoresizingMaskIntoConstraints = false
        for project in projects {
            targetPopup.addItem(withTitle: "New thread: \(project.title)")
            targetPopup.lastItem?.representedObject = ResumeTargetChoice(.t3NewThread(project))
        }
        for pending in existingPending {
            targetPopup.addItem(withTitle: "Same thread as: \(pending.sessionTitle)")
            targetPopup.lastItem?.representedObject = ResumeTargetChoice(.sameThreadAs(pending.id, pending.sessionTitle))
        }
        for session in recentT3.prefix(15) {
            targetPopup.addItem(withTitle: "T3: \(session.title) (\(session.projectName))")
            targetPopup.lastItem?.representedObject = ResumeTargetChoice(.t3Thread(session))
        }
        for session in recentCodex.prefix(10) {
            targetPopup.addItem(withTitle: "Codex: \(session.title)")
            targetPopup.lastItem?.representedObject = ResumeTargetChoice(.codexSession(id: session.id, title: session.title))
        }
        targetPopup.addItem(withTitle: "T3 Code Webhook URL…")
        targetPopup.lastItem?.representedObject = ResumeTargetChoice(.t3Webhook)
        targetPopup.addItem(withTitle: "Custom Codex CLI session ID…")
        targetPopup.lastItem?.representedObject = ResumeTargetChoice(.customCodex)

        let tableView = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Target"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 22
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.allowsEmptySelection = false

        let resultsScroll = NSScrollView()
        resultsScroll.documentView = tableView
        resultsScroll.hasVerticalScroller = true
        resultsScroll.autohidesScrollers = true
        resultsScroll.borderType = .bezelBorder
        resultsScroll.wantsLayer = true
        resultsScroll.layer?.cornerRadius = 6
        resultsScroll.layer?.masksToBounds = true
        resultsScroll.shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 10
            s.shadowOffset = NSSize(width: 0, height: -3)
            s.shadowColor = NSColor.black.withAlphaComponent(0.35)
            return s
        }()
        resultsScroll.translatesAutoresizingMaskIntoConstraints = false
        resultsScroll.isHidden = true

        let customIDField = NSTextField(string: "")
        customIDField.placeholderString = "Codex session UUID or exact name"
        customIDField.translatesAutoresizingMaskIntoConstraints = false
        customIDField.isHidden = !(recentT3.isEmpty && recentCodex.isEmpty)

        let modelPopup = NSPopUpButton()
        modelPopup.translatesAutoresizingMaskIntoConstraints = false
        let modelChoices: [(label: String, value: String?)] = [
            ("Default (keep thread model)", nil),
            ("GPT-6.3-Astra", "gpt-6.3-astra"),
            ("GPT-6.2-Sol", "gpt-6.2-sol"),
            ("GPT-6-Luna", "gpt-6-luna"),
        ]
        for choice in modelChoices {
            modelPopup.addItem(withTitle: choice.label)
            modelPopup.lastItem?.representedObject = choice.value as AnyObject?
        }

        let thinkingPopup = NSPopUpButton()
        thinkingPopup.translatesAutoresizingMaskIntoConstraints = false
        let thinkingChoices: [(label: String, value: String?)] = [
            ("Default", nil),
            ("Low", "low"),
            ("Medium", "medium"),
            ("High", "high"),
            ("XHigh", "xhigh"),
        ]
        for choice in thinkingChoices {
            thinkingPopup.addItem(withTitle: choice.label)
            thinkingPopup.lastItem?.representedObject = choice.value as AnyObject?
        }

        let promptScroll = NSTextView.scrollableTextView()
        let promptTextView = (promptScroll.documentView as? NSTextView) ?? NSTextView()
        promptTextView.string = ScheduledContinuation.defaultPrompt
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
        promptScroll.heightAnchor.constraint(equalToConstant: 64).isActive = true

        let repeatCheckbox = NSButton(checkboxWithTitle: "Repeat on each usage reset until cancelled", target: nil, action: nil)
        repeatCheckbox.state = .off
        repeatCheckbox.translatesAutoresizingMaskIntoConstraints = false

        let triggerPopup = NSPopUpButton()
        triggerPopup.translatesAutoresizingMaskIntoConstraints = false
        triggerPopup.addItem(withTitle: "On usage reset")
        triggerPopup.addItem(withTitle: "At specific time")
        if !existingPending.isEmpty {
            triggerPopup.addItem(withTitle: "After queued message")
        }

        let datePicker = NSDatePicker()
        datePicker.datePickerElements = [.yearMonthDay, .hourMinute]
        datePicker.dateValue = resetAt
        datePicker.translatesAutoresizingMaskIntoConstraints = false
        datePicker.isHidden = true

        let parentPopup = NSPopUpButton()
        parentPopup.translatesAutoresizingMaskIntoConstraints = false
        for pending in existingPending {
            parentPopup.addItem(withTitle: "After: \(pending.sessionTitle)")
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

        final class TriggerVisibilityHandler: NSObject {
            let triggerPopup: NSPopUpButton
            let datePicker: NSDatePicker
            let parentPopup: NSPopUpButton
            let conditionPopup: NSPopUpButton
            let hasPending: Bool
            let alert: NSAlert

            init(
                triggerPopup: NSPopUpButton,
                datePicker: NSDatePicker,
                parentPopup: NSPopUpButton,
                conditionPopup: NSPopUpButton,
                hasPending: Bool,
                alert: NSAlert
            ) {
                self.triggerPopup = triggerPopup
                self.datePicker = datePicker
                self.parentPopup = parentPopup
                self.conditionPopup = conditionPopup
                self.hasPending = hasPending
                self.alert = alert
            }

            @objc func triggerChanged() {
                let idx = triggerPopup.indexOfSelectedItem
                datePicker.isHidden = (idx != 1)
                let showAfter = hasPending && (idx == 2)
                parentPopup.isHidden = !showAfter
                conditionPopup.isHidden = !showAfter
                alert.layout()
            }
        }

        let triggerHandler = TriggerVisibilityHandler(
            triggerPopup: triggerPopup,
            datePicker: datePicker,
            parentPopup: parentPopup,
            conditionPopup: conditionPopup,
            hasPending: !existingPending.isEmpty,
            alert: alert
        )
        triggerPopup.target = triggerHandler
        triggerPopup.action = #selector(TriggerVisibilityHandler.triggerChanged)

        stack.addArrangedSubview(NSTextField(labelWithString: "Target thread / session"))
        stack.addArrangedSubview(targetPopup)
        stack.addArrangedSubview(searchField)
        stack.addArrangedSubview(customIDField)
        stack.addArrangedSubview(NSTextField(labelWithString: "When to send"))
        stack.addArrangedSubview(triggerPopup)
        stack.addArrangedSubview(datePicker)
        if !existingPending.isEmpty {
            stack.addArrangedSubview(parentPopup)
            stack.addArrangedSubview(conditionPopup)
        }
        stack.addArrangedSubview(NSTextField(labelWithString: "Model"))
        stack.addArrangedSubview(modelPopup)
        stack.addArrangedSubview(NSTextField(labelWithString: "Thinking level"))
        stack.addArrangedSubview(thinkingPopup)
        stack.addArrangedSubview(NSTextField(labelWithString: "Message"))
        stack.addArrangedSubview(promptScroll)
        stack.addArrangedSubview(repeatCheckbox)

        container.addSubview(stack)
        container.addSubview(resultsScroll)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            targetPopup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            searchField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            customIDField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            triggerPopup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            datePicker.widthAnchor.constraint(equalTo: stack.widthAnchor),
            modelPopup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            thinkingPopup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            promptScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            resultsScroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 4),
            resultsScroll.leadingAnchor.constraint(equalTo: searchField.leadingAnchor),
            resultsScroll.trailingAnchor.constraint(equalTo: searchField.trailingAnchor),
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
            alert: alert,
            allT3: recentT3,
            allCodex: recentCodex
        )
        searchField.delegate = handler
        targetPopup.target = handler
        targetPopup.action = #selector(PopupVisibilityHandler.selectionChanged)
        tableView.dataSource = handler
        tableView.delegate = handler
        alert.accessoryView = container
        handler.rebuildResults()
        handler.selectionChanged()

        let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "w" {
                NSApp.abortModal()
                return nil
            }
            return event
        }
        let outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            NSApp.abortModal()
        }
        let localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            let alertWindow = alert.window
            if let window = event.window, window.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
                return event
            }
            let screenPoint = NSEvent.mouseLocation
            if event.window !== alertWindow, !alertWindow.frame.contains(screenPoint) {
                NSApp.abortModal()
                return nil
            }
            return event
        }

        NSApp.activate(ignoringOtherApps: true)
        let response = withExtendedLifetime((handler, triggerHandler)) {
            alert.runModal()
        }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        guard response == .alertFirstButtonReturn else { return }

        let prompt = promptTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalPrompt = prompt.isEmpty ? ScheduledContinuation.defaultPrompt : prompt
        let selectedModel = modelPopup.selectedItem?.representedObject as? String
        let selectedThinking = thinkingPopup.selectedItem?.representedObject as? String
        let repeatOnReset = (repeatCheckbox.state == .on)

        let selectedTrigger: ScheduleTrigger
        switch triggerPopup.indexOfSelectedItem {
        case 1:
            selectedTrigger = .atTime(datePicker.dateValue, waitForQuota: false)
        case 2:
            if let parentID = parentPopup.selectedItem?.representedObject as? UUID {
                let rawCond = conditionPopup.selectedItem?.representedObject as? String
                let cond = rawCond.flatMap(DependencyCondition.init(rawValue:)) ?? .threadCompleted
                selectedTrigger = .afterItem(parentID: parentID, condition: cond, delaySeconds: 0)
            } else {
                selectedTrigger = .onQuotaReset(resetsAt: resetAt, bufferSeconds: ScheduledContinuation.defaultBufferSeconds)
            }
        default:
            selectedTrigger = .onQuotaReset(resetsAt: resetAt, bufferSeconds: ScheduledContinuation.defaultBufferSeconds)
        }

        guard let choice = handler.selectedChoice else { return }
        switch choice.kind {
        case let .t3NewThread(project):
            ContinuationStore.shared.schedule(
                providerID: provider.id,
                target: .t3NewThread(projectID: project.id, projectName: project.title),
                sessionTitle: "New thread (\(project.title))",
                prompt: finalPrompt,
                model: selectedModel,
                thinkingLevel: selectedThinking,
                repeatOnReset: repeatOnReset,
                resetsAt: resetAt,
                trigger: selectedTrigger
            )
        case let .sameThreadAs(parentID, parentTitle):
            ContinuationStore.shared.schedule(
                providerID: provider.id,
                target: .sameThreadAs(parentItemID: parentID),
                sessionTitle: "Same thread: \(parentTitle)",
                prompt: finalPrompt,
                model: selectedModel,
                thinkingLevel: selectedThinking,
                repeatOnReset: repeatOnReset,
                resetsAt: resetAt,
                trigger: selectedTrigger
            )
        case let .t3Thread(session):
            ContinuationStore.shared.schedule(
                providerID: provider.id,
                target: .t3Thread(id: session.id),
                sessionTitle: session.title,
                prompt: finalPrompt,
                model: selectedModel,
                thinkingLevel: selectedThinking,
                repeatOnReset: repeatOnReset,
                resetsAt: resetAt,
                trigger: selectedTrigger
            )
        case let .codexSession(id, title):
            ContinuationStore.shared.schedule(
                providerID: provider.id,
                target: .codexSession(id: id),
                sessionTitle: title,
                prompt: finalPrompt,
                model: selectedModel,
                thinkingLevel: selectedThinking,
                repeatOnReset: repeatOnReset,
                resetsAt: resetAt,
                trigger: selectedTrigger
            )
        case .t3Webhook:
            let webhookURL = customIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !webhookURL.isEmpty else { return }
            ContinuationStore.shared.schedule(
                providerID: provider.id,
                target: .t3Webhook(url: webhookURL),
                sessionTitle: "T3 Webhook",
                prompt: finalPrompt,
                model: selectedModel,
                thinkingLevel: selectedThinking,
                repeatOnReset: repeatOnReset,
                resetsAt: resetAt,
                trigger: selectedTrigger
            )
        case .customCodex:
            let customID = customIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !customID.isEmpty else { return }
            ContinuationStore.shared.schedule(
                providerID: provider.id,
                target: .codexSession(id: customID),
                sessionTitle: customID,
                prompt: finalPrompt,
                model: selectedModel,
                thinkingLevel: selectedThinking,
                repeatOnReset: repeatOnReset,
                resetsAt: resetAt,
                trigger: selectedTrigger
            )
        }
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

final class PointerButton: NSButton {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
