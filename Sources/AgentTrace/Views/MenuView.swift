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
                onSelect: { [weak self] session in
                    self?.handleSessionSelect(session)
                },
                onDismiss: { [weak self] session in
                    self?.settings.dismissSession(session.id)
                },
                onRestoreHidden: { [weak self] in
                    self?.settings.restoreDismissedSessions()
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
                    let card = ProviderCardView(
                        provider: provider,
                        state: store.state(for: provider),
                        showResetCountdown: settings.showResetCountdown,
                        accounts: isCodexGroup ? codexAccounts : [],
                        onSelectAccount: { [weak self] id in
                            self?.settings.selectedCodexAccountID = id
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
