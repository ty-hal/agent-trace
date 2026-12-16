# Runway — Agent Session Awareness Implementation Handoff

> **Target executor:** Cursor (or any autonomous coding agent)
> **Repository:** `/Users/tyhal/Documents/code/runway`
> **Goal:** Expand Runway from a quota-only menu-bar monitor into a lightweight **T3 Code agent session & activity monitor** with optional completion/attention notifications and optional unprivileged idle-sleep prevention, while keeping all existing quota monitoring intact.

---

## 1. Non-Negotiable Constraints & Architecture Rules

Read `AGENTS.md` and inspect the existing code before editing. Note that Runway was migrated from SwiftUI `MenuBarExtra` to **pure AppKit** (`NSStatusItem`, `NSPopover`, `NSViewController`). Follow the live codebase conventions:

1. **Zero external dependencies.** Stay on macOS 26+ AppKit/Foundation/UserNotifications/IOKit (`Package.swift` uses Swift 5 language mode).
2. **Preserve all existing quota-monitoring behavior.** `UsageStore`, `ProviderRegistry`, and existing quota cards/bars must continue working identically.
3. **Pure AppKit UI & native semantic colors only.** No custom colors, no SwiftUI `MenuBarExtra`. Reuse `NSStackView`, `NSBox`, `NSTextField`, `NSSwitch`, `Logo.image(...)`, and `MenuBarLabel`.
4. **Low idle RAM & zero idle wakeups.**
   - `RunwayApp` tears down `NSPopover.contentViewController` when closed — keep this.
   - Pause all background polling timers on `NSWorkspace.willSleepNotification` / `screensDidSleepNotification` and resume on wake (just like `UsageStore`).
5. **Read-only agent integration.** Never auto-approve requests, never send messages to agents, never mutate `~/.codex/hooks.json` or `~/.gemini/config/hooks.json`, and do not install privileged helpers or closed-lid `pmset` overrides.
6. **Do not integrate ChatGPT Desktop (`ChatGPT.app`)** — it is sandboxed with no documented local session API. Do not add Snoozy-style CLI hooks in this pass (T3 Code's Antigravity ACP isolates its config under `~/.t3/userdata/providers/antigravity/<hash>/config/` and does not load `~/.gemini/config/hooks.json`).

---

## 2. Verified Data Source: Local T3 Code CLI (`t3`)

T3 Code (`t3 v0.1.16` at `/Users/tyhal/.local/bin/t3`, paired with `/Applications/T3 Code (Beta).app`) talks directly to the local T3 server **without OAuth and without T3 Connect**.

### Verified JSON shape (`t3 thread list --json`)

```json
{
  "threadId": "b9fdbf21-2c03-4a96-b0ca-9c789a741860",
  "projectId": "4bd91462-43dd-4cfa-9ab0-f5febdf01859",
  "title": "Desktop Agent Session Monitoring",
  "link": "https://app.t3.codes/threads/26348ff8-3df3-44ec-aa15-fc1f635c37d2/b9fdbf21-2c03-4a96-b0ca-9c789a741860",
  "status": "running",
  "providerInstanceId": "antigravity",
  "model": "gemini-4-neon",
  "waitingForInput": false,
  "pendingBackgroundTasks": [],
  "parentThreadId": null,
  "createdAt": "2026-12-16T02:17:15.616Z",
  "updatedAt": "2026-12-16T02:18:00.230Z"
}
```

### Important Discovery Step (Do First)
`t3 thread list` defaults to the current directory unless `--project` is passed. Before finalizing `T3CodeSessionSource`, verify on this machine how to list threads across **all** projects:
- Check `t3 thread list --help` / `t3 project --help` or whether `t3` accepts an `--all` / `--all-projects` flag or lists projects via `t3 project list --json`.
- If `t3 thread list` is per-project, enumerate project IDs/paths cleanly (preferring documented `t3` CLI commands; only fall back to reading project metadata if no CLI listing exists, and document any fallback).
- Also verify `NSWorkspace.shared.open(URL(string: thread.link)!)` activates `/Applications/T3 Code (Beta).app` directly (T3 Code's `DesktopWebLinks.ts` handles `https://app.t3.codes/threads/...`). If it opens a browser instead, test `t3 app <projectPath>` or `NSWorkspace.shared.open([url], withApplicationAt: t3AppURL, configuration: ...)`.

---

## 3. File-by-File Implementation Blueprint

### Phase 1 — Core Models, T3 Session Source & Store
1. **Create `Sources/Runway/Core/SessionModels.swift`**
   - `enum AgentSessionState: String, Equatable, Sendable { case working, waitingForInput, completed, failed, unknown }`
   - `struct AgentSession: Identifiable, Equatable, Sendable`:
     - `id: String` (`threadId`)
     - `providerID: String` (normalized to Runway provider IDs: `"codex"`, `"antigravity"`, `"claude"`, `"opencode"`, or raw `providerInstanceId`)
     - `model: String?`
     - `projectID: String`
     - `projectName: String` (friendly name if resolvable, else short project label)
     - `title: String`
     - `state: AgentSessionState`
     - `startedAt: Date?` (`createdAt`)
     - `updatedAt: Date?` (`updatedAt`)
     - `openURL: URL?` (`link`)
     - `isSubagent: Bool` (`parentThreadId != nil`)
   - State mapping helper (unit-testable):
     - `status == "running"` && `waitingForInput == true` → `.waitingForInput`
     - `status == "running"` → `.working`
     - `status == "completed"` → `.completed`
     - `status == "error"` || `status == "failed"` → `.failed`
     - otherwise → `.unknown`
   - Defensive `Decodable` DTOs so missing/extra keys in future `t3` versions never fail decoding.

2. **Create `Sources/Runway/Core/T3CodeSessionSource.swift`**
   - Protocol `SessionSource: Sendable { func fetchSessions() async throws -> [AgentSession] }`.
   - `T3CodeSessionSource` locates `t3` (check `~/.local/bin/t3`, `/opt/homebrew/bin/t3`, `/usr/local/bin/t3`, or `LoginShellEnv`), runs it asynchronously via `Process` with a short timeout (e.g. 5s), and parses JSON.
   - Graceful degradation: if `t3` is not installed or T3 Code server is not running, return an empty list / `.unavailable` state without spamming logs or showing an error banner when T3 Code is simply closed.

3. **Create `Sources/Runway/Store/SessionStore.swift`**
   - `@MainActor final class SessionStore` (`.shared`, plus `static func preview(sessions: [AgentSession], ...) -> SessionStore` for `CaptureSuite`).
   - `static let didChangeNotification = Notification.Name("RunwaySessionStoreDidChange")`.
   - Adaptive polling via `DispatchSourceTimer`:
     - Fast cadence (e.g., 5s) while any session is `.working`/`.waitingForInput` or while the popover is open.
     - Relaxed cadence (e.g., 15–20s) when idle.
     - Paused on `NSWorkspace.willSleepNotification` / `screensDidSleepNotification`, resumed on wake.
   - Derived helpers: `activeSessions` (`.working` or `.waitingForInput`), `recentCompletedSessions` (e.g. completed/failed within last 15 min, capped at 3–5 rows), `activeCount(for providerID: String)`, `hasWorkingSessions: Bool`.
   - Track previous `[String: AgentSessionState]` to emit transition callbacks for notifications.

4. **Update `Sources/Runway/Store/AppSettings.swift`**
   - Add persisted settings (with `UserDefaults` keys + `didChangeNotification`):
     - `sessionMonitoringEnabled: Bool` (default `true`)
     - `sessionNotificationsEnabled: Bool` (default `false` until user opts in, or `true` with clean permission request on toggle)
     - `preventIdleSleepWhileWorking: Bool` (default `false` — strictly opt-in)
     - `preventSleepOnBattery: Bool` (default `false` — AC-only by default)
     - `preventSleepMinBatteryPercent: Int` (default `25`, used only when `preventSleepOnBattery == true`)

### Phase 2 — UI, Deep Linking & Notifications
5. **Update `Sources/Runway/App/MenuBarLabel.swift` & `Sources/Runway/App/RunwayApp.swift`**
   - Start `SessionStore.shared.start()` in `RunwayApp.applicationDidFinishLaunching` and observe `SessionStore.didChangeNotification`.
   - Extend `MenuBarLabel.Token` with an optional `activeCount: Int = 0` (or `needsAttention: Bool = false`) so providers with active T3 sessions show a compact, crisp template-friendly indicator (e.g., subtle dot or `•2`) without bloating the menu bar.
   - Pass `SessionStore.shared` into `MenuViewController`.

6. **Create `Sources/Runway/Views/SessionListView.swift` & Update `Sources/Runway/Views/MenuView.swift`**
   - Add a compact **Sessions** section in `MenuViewController` (only shown when `sessionMonitoringEnabled` is on and there are active or recent sessions; or a single subtle "No active sessions" line when enabled).
   - Each row displays:
     - Provider template logo (`Logo.image(named:)`), thread title (truncated cleanly to 1 line), project name + elapsed time (`updatedAt` / `startedAt`, e.g., `2m`), and semantic status dot/badge:
       - `.working` → `.systemBlue` or `.systemGreen`
       - `.waitingForInput` → `.systemOrange` ("Needs input")
       - `.completed` → `.secondaryLabelColor`
       - `.failed` → `.systemRed`
     - Clicking a row opens the thread in T3 Code and closes the popover.
   - Keep the popover width at `320pt` and compact vertical rhythm.

7. **Update `Sources/Runway/Views/SettingsView.swift`**
   - Add a **Sessions** section (Enable T3 Code session monitoring, Notify on completion / attention) and a **Power** section (Prevent idle sleep while agents are working, Allow on battery, minimum battery %).

8. **Create `Sources/Runway/Core/SessionNotifier.swift`**
   - Uses `UNUserNotificationCenter` to notify when a session transitions from `.working` → `.waitingForInput`, `.completed`, or `.failed`.
   - Clicking the notification opens the session's `openURL` in T3 Code.
   - Guard against `swift run` (unbundled) where `UNUserNotificationCenter.current()` can crash if there is no bundle identifier — check `Bundle.main.bundleIdentifier != nil`.

### Phase 3 — Optional Unprivileged Idle-Sleep Prevention
9. **Create `Sources/Runway/Core/PowerAssertionManager.swift`**
   - Clean-room implementation using `IOKit.pwr_mgt` (`IOPMAssertionCreateWithName` with `kIOPMAssertPreventUserIdleSystemSleep`, `IOPMAssertionRelease`) and `IOKit.ps` (`IOPSCopyPowerSourcesInfo`, `IOPSCopyPowerSourcesList`, `IOPSGetPowerSourceDescription`).
   - Hold assertion **only** when:
     1. `settings.preventIdleSleepWhileWorking == true`
     2. `sessionStore.hasWorkingSessions == true` (do **not** hold for `.waitingForInput` or `.completed`)
     3. Power check passes: AC power, OR (`preventSleepOnBattery == true` AND `batteryPercent >= preventSleepMinBatteryPercent` AND `!ProcessInfo.processInfo.isLowPowerModeEnabled`)
     4. Safety cap: release if no session `updatedAt` has changed for 2 hours.
   - Always release in `deinit` and on `NSApplication.willTerminateNotification`.
   - Show a tiny indicator in the popover footer (e.g., `"Keeping Mac awake"`) when an assertion is actively held.

### Phase 4 — Tests & Visual Capture
10. **Add Unit Tests in `Tests/RunwayTests/`**
    - `SessionModelsTests.swift`: JSON decoding of `t3 thread list --json` fixtures, state mapping (`working`, `waitingForInput`, `completed`, `failed`, unknown/missing fields).
    - `SessionStoreTests.swift`: transition detection (only fires notifications on `working` → terminal/waiting, not on initial load), active counts per provider.
    - `PowerAssertionPolicyTests.swift`: pure policy tests for AC vs battery, battery floor, Low Power Mode, `waitingForInput` releasing hold, 2-hour stale cap.
    - Update `MenuBarLabelTests.swift` if `MenuBarLabel.Token` changes.
11. **Update `Sources/Runway/App/CaptureSuite.swift`**
    - Add realistic preview `AgentSession` fixtures (e.g., 1 Antigravity `.working`, 1 Codex `.waitingForInput`, 1 recent `.completed`) to `CaptureSuite` so `make capture` renders:
      - `artifacts/latest/popover.png` (with both Sessions and Quota cards)
      - `artifacts/latest/menubar.png` (with active indicator)
      - `artifacts/latest/settings.png` (with new Sessions & Power settings)

---

## 4. Iteration, Testing & Visual Verification Loop

Execute this loop after each meaningful milestone and **do not stop until all acceptance criteria pass**:

```bash
# 1. Fast compile + unit tests
make test

# 2. Full release bundle build + unit tests
make check

# 3. Off-screen UI render (no Screen Recording permission needed)
make capture
```

### Visual Inspection Loop (Required)
After `make capture`, **open and visually inspect all three generated PNGs**:
- `artifacts/latest/popover.png`
- `artifacts/latest/menubar.png`
- `artifacts/latest/settings.png`

Check for:
- Text truncation, clipping, or overlapping labels at `320pt` popover width and `360pt` settings width.
- Proper dark-mode contrast and semantic colors (no hard-coded custom RGBs).
- Clean alignment between provider logos, session titles, status badges, and elapsed times.
- Menu bar template image crispness and spacing.
- If **any** visual defect is present, fix the layout, re-run `make capture`, and re-inspect until clean.

### Live Smoke Test (Final Verification)
```bash
# Launch the built app bundle
make start

# Verify sleep assertion behavior when enabled + a T3 thread is running:
pmset -g assertions | grep -i runway || true
```
- Verify clicking a session row in the popover focuses `/Applications/T3 Code (Beta).app` on the right thread.
- Verify quitting Runway (`pkill -x Runway`) leaves **zero** lingering `IOPMAssertion`s in `pmset -g assertions`.

---

## 5. Definition of Done (Acceptance Criteria)

- [ ] `make check` (`build` + `test`) exits 0 with all existing and new tests passing.
- [ ] `make capture` exits 0 and `artifacts/latest/{popover,menubar,settings}.png` are visually verified clean with no clipping, overlap, or layout regressions.
- [ ] Existing quota cards (Claude, Codex, OpenCode, Antigravity) render and refresh identically to before.
- [ ] Active T3 Code sessions (Codex and Antigravity) appear with accurate provider icon, project/title, state (`working`, `waitingForInput`, `completed`, `failed`), and elapsed time.
- [ ] Clicking a session opens/focuses it in T3 Code desktop.
- [ ] Notifications fire only on real state transitions (not on app launch) and respect the Settings toggle.
- [ ] Idle-sleep prevention is off by default, requires no root/helper, respects AC/battery settings, and releases cleanly on idle and app termination (verified via `pmset -g assertions`).
- [ ] No modifications to `~/.codex/hooks.json`, `~/.gemini/config/hooks.json`, or system `pmset` settings.
