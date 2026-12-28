import Foundation
import ServiceManagement

@MainActor
final class AppSettings {
    static let shared = AppSettings()

    static let refreshPresets = [1, 2, 5, 10, 15, 30]
    static let refreshRange = 1...240

    static let didChangeNotification = Notification.Name("AgentTraceAppSettingsDidChange")
    static let refreshIntervalChangedNotification = Notification.Name("AgentTraceRefreshIntervalDidChange")
    static let hiddenProvidersChangedNotification = Notification.Name("AgentTraceHiddenProvidersDidChange")
    static let sessionMonitoringChangedNotification = Notification.Name("AgentTraceSessionMonitoringDidChange")
    static let dismissedSessionsChangedNotification = Notification.Name("AgentTraceDismissedSessionsDidChange")
    nonisolated static let t3MCPTokenKey = "t3MCPToken"

    private let defaults = UserDefaults.standard
    private enum Key {
        static let refreshIntervalMinutes = "refreshIntervalMinutes"
        static let showResetCountdown = "showResetCountdown"
        static let hiddenProviderIDs = "hiddenProviderIDs"
        static let sessionMonitoringEnabled = "sessionMonitoringEnabled"
        static let sessionNotificationsEnabled = "sessionNotificationsEnabled"
        static let sessionAuditLogEnabled = "sessionAuditLogEnabled"
        static let dismissedSessionIDs = "dismissedSessionIDs"
        static let preventIdleSleepWhileWorking = "preventIdleSleepWhileWorking"
        static let preventSleepOnBattery = "preventSleepOnBattery"
        static let preventSleepMinBatteryPercent = "preventSleepMinBatteryPercent"
        static let showAllCodexAccounts = "showAllCodexAccounts"
        static let selectedCodexAccountID = "selectedCodexAccountID"
    }

    var unattendedDispatchPaused: Bool {
        get { defaults.bool(forKey: "unattendedDispatchPaused") }
        set { defaults.set(newValue, forKey: "unattendedDispatchPaused") }
    }

    var showAllCodexAccounts: Bool {
        didSet {
            guard showAllCodexAccounts != oldValue else { return }
            defaults.set(showAllCodexAccounts, forKey: Key.showAllCodexAccounts)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    /// The Codex account picked in the popover; also drives the menu-bar number.
    var selectedCodexAccountID: String? {
        didSet {
            guard selectedCodexAccountID != oldValue else { return }
            defaults.set(selectedCodexAccountID, forKey: Key.selectedCodexAccountID)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var refreshIntervalMinutes: Int {
        didSet {
            guard refreshIntervalMinutes != oldValue else { return }
            defaults.set(refreshIntervalMinutes, forKey: Key.refreshIntervalMinutes)
            NotificationCenter.default.post(name: Self.refreshIntervalChangedNotification, object: self)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var showResetCountdown: Bool {
        didSet {
            guard showResetCountdown != oldValue else { return }
            defaults.set(showResetCountdown, forKey: Key.showResetCountdown)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var hiddenProviderIDs: Set<String> {
        didSet {
            guard hiddenProviderIDs != oldValue else { return }
            defaults.set(Array(hiddenProviderIDs), forKey: Key.hiddenProviderIDs)
            NotificationCenter.default.post(name: Self.hiddenProvidersChangedNotification, object: self)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var sessionMonitoringEnabled: Bool {
        didSet {
            guard sessionMonitoringEnabled != oldValue else { return }
            defaults.set(sessionMonitoringEnabled, forKey: Key.sessionMonitoringEnabled)
            NotificationCenter.default.post(name: Self.sessionMonitoringChangedNotification, object: self)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var sessionNotificationsEnabled: Bool {
        didSet {
            guard sessionNotificationsEnabled != oldValue else { return }
            defaults.set(sessionNotificationsEnabled, forKey: Key.sessionNotificationsEnabled)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var sessionAuditLogEnabled: Bool {
        didSet {
            guard sessionAuditLogEnabled != oldValue else { return }
            defaults.set(sessionAuditLogEnabled, forKey: Key.sessionAuditLogEnabled)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var t3MCPToken: String {
        didSet {
            guard t3MCPToken != oldValue else { return }
            defaults.set(t3MCPToken, forKey: Self.t3MCPTokenKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var dismissedSessionIDs: Set<String> {
        didSet {
            guard dismissedSessionIDs != oldValue else { return }
            defaults.set(Array(dismissedSessionIDs), forKey: Key.dismissedSessionIDs)
            NotificationCenter.default.post(name: Self.dismissedSessionsChangedNotification, object: self)
        }
    }

    var preventIdleSleepWhileWorking: Bool {
        didSet {
            guard preventIdleSleepWhileWorking != oldValue else { return }
            defaults.set(preventIdleSleepWhileWorking, forKey: Key.preventIdleSleepWhileWorking)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var preventSleepOnBattery: Bool {
        didSet {
            guard preventSleepOnBattery != oldValue else { return }
            defaults.set(preventSleepOnBattery, forKey: Key.preventSleepOnBattery)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var preventSleepMinBatteryPercent: Int {
        didSet {
            let clamped = min(max(preventSleepMinBatteryPercent, 5), 95)
            if clamped != preventSleepMinBatteryPercent {
                preventSleepMinBatteryPercent = clamped
                return
            }
            guard preventSleepMinBatteryPercent != oldValue else { return }
            defaults.set(preventSleepMinBatteryPercent, forKey: Key.preventSleepMinBatteryPercent)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    private(set) var launchAtLogin: Bool

    private init() {
        let stored = defaults.object(forKey: Key.refreshIntervalMinutes) as? Int
        refreshIntervalMinutes = stored.map {
            min(max($0, Self.refreshRange.lowerBound), Self.refreshRange.upperBound)
        } ?? 5
        showResetCountdown = defaults.object(forKey: Key.showResetCountdown) as? Bool ?? true
        hiddenProviderIDs = Set(defaults.array(forKey: Key.hiddenProviderIDs) as? [String] ?? [])
        sessionMonitoringEnabled = defaults.object(forKey: Key.sessionMonitoringEnabled) as? Bool ?? true
        sessionNotificationsEnabled = defaults.object(forKey: Key.sessionNotificationsEnabled) as? Bool ?? false
        sessionAuditLogEnabled = defaults.object(forKey: Key.sessionAuditLogEnabled) as? Bool ?? true
        t3MCPToken = defaults.string(forKey: Self.t3MCPTokenKey) ?? ""
        dismissedSessionIDs = Set(defaults.array(forKey: Key.dismissedSessionIDs) as? [String] ?? [])
        preventIdleSleepWhileWorking = defaults.object(forKey: Key.preventIdleSleepWhileWorking) as? Bool ?? false
        preventSleepOnBattery = defaults.object(forKey: Key.preventSleepOnBattery) as? Bool ?? false
        let storedBattery = defaults.object(forKey: Key.preventSleepMinBatteryPercent) as? Int ?? 25
        preventSleepMinBatteryPercent = min(max(storedBattery, 5), 95)
        showAllCodexAccounts = defaults.bool(forKey: Key.showAllCodexAccounts)
        selectedCodexAccountID = defaults.string(forKey: Key.selectedCodexAccountID)
        launchAtLogin = Self.isLoginEnabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("AgentTrace: launch-at-login \(enabled ? "register" : "unregister") failed: \(error.localizedDescription)")
        }
        launchAtLogin = Self.isLoginEnabled
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private static var isLoginEnabled: Bool {
        switch SMAppService.mainApp.status {
        // `.requiresApproval` took effect and only awaits approval in Login Items.
        case .enabled, .requiresApproval: return true
        default: return false
        }
    }

    func isVisible(_ provider: any UsageProvider) -> Bool {
        !hiddenProviderIDs.contains(provider.id)
    }

    func isSessionDismissed(_ sessionID: String) -> Bool {
        dismissedSessionIDs.contains(sessionID)
    }

    func dismissSession(_ sessionID: String) {
        dismissedSessionIDs.insert(sessionID)
    }

    func restoreDismissedSessions() {
        dismissedSessionIDs.removeAll()
    }

    func setVisible(_ provider: any UsageProvider, _ visible: Bool) {
        if visible {
            hiddenProviderIDs.remove(provider.id)
        } else {
            hiddenProviderIDs.insert(provider.id)
        }
    }
}
