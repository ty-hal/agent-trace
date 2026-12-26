import AppKit

@main
@MainActor
final class AgentTraceApp: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsWindow: NSWindow?
    private var observers: [NSObjectProtocol] = []

    static func main() {
        if UsageCLI.runIfRequested() { return }
        if ScheduleCLI.runIfRequested() { return }
        let app = NSApplication.shared
        let delegate = AgentTraceApp()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        setupMainMenu()
        if CaptureSuite.runIfRequested() { return }

        setupStatusItem()
        observeState()
        updateMenuBarImage()
        UsageStore.shared.start()
        if AppSettings.shared.sessionNotificationsEnabled {
            SessionNotifier.shared.requestAuthorizationIfNeeded()
        }
        SessionStore.shared.start { sessions in
            SessionNotifier.shared.notify(sessions: sessions)
            SessionAuditLogger.shared.record(
                transitions: sessions,
                sessionStore: SessionStore.shared,
                usageStore: UsageStore.shared
            )
        }
        NotificationCenter.default.addObserver(
            forName: SessionStore.didChangeNotification,
            object: SessionStore.shared,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                SessionAuditLogger.shared.observeActiveSessions(
                    SessionStore.shared.sessions,
                    sessionStore: SessionStore.shared,
                    usageStore: UsageStore.shared
                )
            }
        }
        PowerAssertionManager.shared.start(sessionStore: SessionStore.shared)
        ContinuationStore.shared.start(usageStore: UsageStore.shared, sessionStore: SessionStore.shared)
        ConfigStore.shared.scan()
        AccessAuditStore.shared.scan()
        AccessAuditStore.shared.startWatching {
            ConfigStore.shared.scan()
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    private func observeState() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UsageStore.didChangeNotification,
            object: UsageStore.shared,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMenuBarImage() }
        })
        observers.append(center.addObserver(
            forName: SessionStore.didChangeNotification,
            object: SessionStore.shared,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMenuBarImage() }
        })
        observers.append(center.addObserver(
            forName: AppSettings.didChangeNotification,
            object: AppSettings.shared,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMenuBarImage() }
        })
    }

    private func updateMenuBarImage() {
        guard let button = statusItem?.button else { return }
        let store = UsageStore.shared
        let settings = AppSettings.shared
        func loadedUsage(_ provider: any UsageProvider) -> ProviderUsage? {
            if case let .loaded(u) = store.state(for: provider) { return u }
            return nil
        }
        let visible = store.providers.filter { settings.isVisible($0) }
        let codex = CodexAccountSelection.Display(
            visible: visible, showAll: false,
            override: settings.selectedCodexAccountID, sessions: SessionStore.shared.sessions)
        let displayed = visible.filter { provider in
            !(provider is CodexProvider) || provider.id == codex.shown.first?.id
        }
        let tokens = displayed.map { provider in
            let usage = loadedUsage(provider)
            return MenuBarLabel.Token(
                logoResource: provider.logoResource,
                text: MenuBarLabel.percentText(usage: usage),
                locked: usage?.isBlocked ?? false
            )
        }
        let descriptions = displayed.map { provider in
            let usage = loadedUsage(provider)
            let value = usage?.isBlocked == true ? "blocked" : MenuBarLabel.percentText(usage: usage)
            return "\(provider.displayName) \(value)"
        }
        button.setAccessibilityLabel((["Agent Trace"] + descriptions).joined(separator: ", "))
        let image = MenuBarLabel.image(tokens: tokens)
        if button.image !== image {
            button.image = image
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if let popover, popover.isShown {
            popover.performClose(sender)
            return
        }
        guard let button = statusItem?.button else { return }

        let controller = MenuViewController(
            store: UsageStore.shared,
            sessionStore: SessionStore.shared,
            settings: AppSettings.shared,
            onCloseMenu: { [weak self] in self?.popover?.performClose(nil) },
            onOpenSettings: { [weak self] in self?.openSettings() },
            onSelectSession: { [weak self] session in
                if let url = session.openURL {
                    T3CodeApp.open(url)
                }
                self?.popover?.performClose(nil)
            }
        )
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.contentViewController = controller
        self.popover = pop
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        // Tear down the popover and its entire view hierarchy when closed to minimize idle RAM.
        SessionStore.shared.isPopoverOpen = false
        popover?.contentViewController = nil
        popover = nil
    }

    private func openSettings() {
        popover?.performClose(nil)
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let controller = SettingsViewController()
        let window = SettingsNSWindow(contentViewController: controller)
        window.title = "Agent Trace Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === settingsWindow {
            settingsWindow?.contentViewController = nil
            settingsWindow = nil
        }
    }
}

private final class SettingsNSWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
