import AppKit
import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// Pure policy inputs for idle-sleep prevention decisions (unit-tested).
struct PowerAssertionPolicyInput: Equatable, Sendable {
    var preventIdleSleepWhileWorking: Bool
    var hasWorkingSessions: Bool
    var onACPower: Bool
    var preventSleepOnBattery: Bool
    var batteryPercent: Int?
    var minBatteryPercent: Int
    var isLowPowerModeEnabled: Bool
    var newestSessionUpdateAge: TimeInterval?
    var staleCap: TimeInterval = 2 * 60 * 60
    var hasPendingContinuation: Bool = false
}

enum PowerAssertionPolicy {
    static func shouldHold(_ input: PowerAssertionPolicyInput) -> Bool {
        if input.hasPendingContinuation {
            if input.onACPower { return true }
            guard input.preventSleepOnBattery else { return false }
            guard !input.isLowPowerModeEnabled else { return false }
            guard let percent = input.batteryPercent, percent >= input.minBatteryPercent else { return false }
            return true
        }
        guard input.preventIdleSleepWhileWorking else { return false }
        guard input.hasWorkingSessions else { return false }
        if let age = input.newestSessionUpdateAge, age >= input.staleCap { return false }

        if input.onACPower { return true }
        guard input.preventSleepOnBattery else { return false }
        guard !input.isLowPowerModeEnabled else { return false }
        guard let percent = input.batteryPercent, percent >= input.minBatteryPercent else { return false }
        return true
    }
}

@MainActor
final class PowerAssertionManager {
    static let shared = PowerAssertionManager()

    private(set) var isHolding = false
    private var assertionID: IOPMAssertionID = 0
    private var observers: [NSObjectProtocol] = []
    private weak var sessionStore: SessionStore?

    static let didChangeNotification = Notification.Name("AgentTracePowerAssertionDidChange")

    func start(sessionStore: SessionStore) {
        self.sessionStore = sessionStore
        guard observers.isEmpty else {
            reevaluate()
            return
        }

        let center = NotificationCenter.default
        for name in [
            SessionStore.didChangeNotification,
            ContinuationStore.didChangeNotification,
            AppSettings.didChangeNotification,
            NSApplication.willTerminateNotification,
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    if note.name == NSApplication.willTerminateNotification {
                        self?.release(reason: "terminate")
                    } else {
                        self?.reevaluate()
                    }
                }
            })
        }
        reevaluate()
    }

    deinit {
        // Best-effort release if still held; MainActor isolation is not available in deinit.
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
        }
    }

    func reevaluate() {
        let settings = AppSettings.shared
        let store = sessionStore ?? SessionStore.shared
        let hasPendingContinuation = ContinuationStore.shared.hasPending
        guard hasPendingContinuation || (settings.preventIdleSleepWhileWorking && store.hasWorkingSessions) else {
            release(reason: "policy")
            return
        }
        let power = Self.readPowerState()
        let newestAge: TimeInterval? = store.sessions
            .compactMap(\.updatedAt)
            .map { Date().timeIntervalSince($0) }
            .min()

        let input = PowerAssertionPolicyInput(
            preventIdleSleepWhileWorking: settings.preventIdleSleepWhileWorking,
            hasWorkingSessions: store.hasWorkingSessions,
            onACPower: power.onACPower,
            preventSleepOnBattery: settings.preventSleepOnBattery,
            batteryPercent: power.batteryPercent,
            minBatteryPercent: settings.preventSleepMinBatteryPercent,
            isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
            newestSessionUpdateAge: newestAge,
            hasPendingContinuation: hasPendingContinuation
        )

        if PowerAssertionPolicy.shouldHold(input) {
            hold()
        } else {
            release(reason: "policy")
        }
    }

    private func hold() {
        guard !isHolding else { return }
        var id: IOPMAssertionID = 0
        let name = "Agent Trace — agent sessions working" as CFString
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name,
            &id
        )
        guard result == kIOReturnSuccess else {
            NSLog("AgentTrace: IOPMAssertionCreateWithName failed: \(result)")
            return
        }
        assertionID = id
        isHolding = true
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private func release(reason: String) {
        guard isHolding || assertionID != 0 else { return }
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
        let wasHolding = isHolding
        isHolding = false
        if wasHolding {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
        _ = reason
    }

    struct PowerState: Equatable, Sendable {
        var onACPower: Bool
        var batteryPercent: Int?
    }

    static func readPowerState() -> PowerState {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return PowerState(onACPower: true, batteryPercent: nil)
        }
        guard let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return PowerState(onACPower: true, batteryPercent: nil)
        }

        var onAC = true
        var percent: Int?
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if let state = description[kIOPSPowerSourceStateKey] as? String {
                onAC = (state == kIOPSACPowerValue)
            }
            if let capacity = description[kIOPSCurrentCapacityKey] as? Int {
                percent = capacity
            }
        }
        if list.isEmpty {
            onAC = true
        }
        return PowerState(onACPower: onAC, batteryPercent: percent)
    }
}
