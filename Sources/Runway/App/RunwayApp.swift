import AppKit

@main
@MainActor
final class RunwayApp: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsWindow: NSWindow?
    private var observers: [NSObjectProtocol] = []

    static func main() {
        let app = NSApplication.shared
        let delegate = RunwayApp()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        if CaptureSuite.runIfRequested() { return }

        setupStatusItem()
        observeState()
        updateMenuBarImage()
        UsageStore.shared.start()
        SessionNotifier.shared.configureIfPossible()
        SessionStore.shared.start { sessions in
            SessionNotifier.shared.notify(sessions: sessions)
        }
        PowerAssertionManager.shared.start(sessionStore: SessionStore.shared)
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
        let sessions = SessionStore.shared
        let settings = AppSettings.shared
        let tokens = store.providers.filter { settings.isVisible($0) }.map { provider -> MenuBarLabel.Token in
            let state = store.state(for: provider)
            let usage: ProviderUsage?
            if case let .loaded(u) = state { usage = u } else { usage = nil }
            let active = settings.sessionMonitoringEnabled ? sessions.activeCount(for: provider.id) : 0
            return MenuBarLabel.Token(
                logoResource: provider.logoResource,
                text: MenuBarLabel.percentText(usage: usage),
                locked: usage?.isBlocked ?? false,
                activeCount: active
            )
        }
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
        window.title = "Runway Settings"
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
