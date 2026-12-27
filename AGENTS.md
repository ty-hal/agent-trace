# Agent Trace

Agent Trace is a minimal macOS menu-bar app showing **5-hour**, **weekly**, and (where the provider has one) **monthly** usage limits for the providers in `ProviderRegistry.all`. SwiftPM executable, macOS 26+, SwiftUI `MenuBarExtra`, menu-bar only (no Dock icon).

## Commands

```bash
make start / make install / make capture   # build+launch, install to ~/Applications, render UI PNGs to artifacts/latest/
swift build                        # debug build (fast compile check)
make test                          # credential/cache regression tests
swift run                          # run unbundled for dev (shows in Dock; resource bundle found beside the executable)
./Scripts/build-app.sh release     # build the real menu-bar app -> build/Agent Trace.app (ad-hoc signed)
open "build/Agent Trace.app"          # launch it
./Scripts/make-icon.sh             # regenerate Assets/AppIcon.icns from the Graphite AI Quota PNG
"build/Agent Trace.app/Contents/MacOS/AgentTrace" --schedule projects --json
"build/Agent Trace.app/Contents/MacOS/AgentTrace" --schedule list --json
"build/Agent Trace.app/Contents/MacOS/AgentTrace" --schedule batch --file chain.json --json
```

There is no linter configured. Run `make test`, then verify app-facing changes by
building the bundle and observing it in the menu bar. Open the popover with a real
mouse click (a CGEvent posted at the item's position, from System Events' `position`
of `menu bar item 1 of menu bar 2`); System Events' `click`/`AXPress` don't open a
`MenuBarExtra` window. Capture with `screencapture -R` around the item, or run `make capture` for an off-screen render of the popover, menu-bar label and settings (no Screen Recording permission needed).

The menu-bar label is one template image of provider logo + percent (`MenuBarLabel`). `make test` uses Swift Testing with the active toolchain’s macro plugin path. Command Line Tools are sufficient.

## Architecture

Data flows: **provider -> store -> views + menu-bar label**.

- **`Core/UsageProvider`** — the protocol every monitored app implements (`id`, `displayName`, `logoResource`, `fetchUsage() async throws -> ProviderUsage`). `ProviderUsage` holds a `fiveHour`, `weekly`, and optional `monthly` `UsageWindow` (each a 0–100 `usedPercent` + optional `resetsAt`). Every provider normalizes to this shape; a nil window is simply not drawn, so only OpenCode Go shows a third bar.
- **`Core/ProviderRegistry.all`** — the single list of active providers. This is the modularity seam.
- **`Store/UsageStore`** (`@MainActor`, `.shared`) — owns `[providerID: ProviderState]`, fetches all providers concurrently in a `TaskGroup`, and drives refreshes. Started from `AppDelegate.applicationDidFinishLaunching`, not from a view's `onAppear`. The refresh cadence comes from `AppSettings` (re-scheduled live via a Combine subscription).
- **`Store/AppSettings`** (`@MainActor`, `.shared`) — user preferences persisted in `UserDefaults`: refresh interval, reset-countdown visibility, per-provider show/hide, and launch-at-login (backed by `SMAppService.mainApp`, not UserDefaults). Single source of truth read by the views and `UsageStore`.
- **`Views/`** — `MenuView` (popover) -> `ProviderCardView` (a native `GroupBox` per provider) -> `UsageBarView` (a native `ProgressView`). `SettingsView` is a separate `Window` scene (id `SettingsWindow.id`), opened from the popover gear button via `openWindow` + `NSApp.activate` — **not** the SwiftUI `Settings` scene, which can't be reliably opened from a MenuBarExtra/LSUIElement app.

### Settings / launch-at-login caveat

Launch-at-login (`SMAppService.mainApp.register()`) only works from the **bundled, signed** app, ideally in `/Applications`; it throws when run via `swift run`. `AppSettings.setLaunchAtLogin` swallows the error and re-reads the real status, so the toggle just stays off in dev.

### Adding a provider (the intended extension path)

1. New type conforming to `UsageProvider` in `Providers/`.
2. Logo PDF in `Sources/AgentTrace/Resources/` (referenced by `logoResource`); add it to `Package.swift` `resources:`.
3. Append to `ProviderRegistry.all`.
   The refresh loop, popover, and menu-bar label pick it up automatically — **except** the menu-bar label only renders the first ~N providers explicitly (see gotcha below).

## Data sources (verified live; reuse the CLIs' own credentials)

- **Codex** (`CodexProvider`): reads `~/.codex/auth.json` (`tokens.access_token` + `tokens.account_id`). Usage: `GET chatgpt.com/backend-api/wham/usage` with `Bearer` + `ChatGPT-Account-Id`. Response `rate_limit.primary_window`/`secondary_window` -> `{used_percent (0-100), reset_at epoch-seconds}`.
- **OpenCode Go** (`OpenCodeProvider`): reads the `opencode` CLI's `~/.local/share/opencode/auth.json` (`opencode-go.key`, honouring `XDG_DATA_HOME`), or `OPENCODE_API_KEY`. Usage: `GET opencode.ai/zen/go/v1/usage` with `Authorization: Bearer`. Response `usage.rolling`/`weekly`/`monthly` -> `{percent (0-100), resetsAt ISO8601}`. Go's limits are dollar caps ($12 per 5 h, $30 weekly, $60 monthly), so `rolling` is the 5-hour window and Go is the only provider that fills `ProviderUsage.monthly`.

### Token refresh policy (deliberate, do not "fix")

- **Codex self-refreshes** on 401 via `auth.openai.com/oauth/token` and **writes the rotated tokens back to `auth.json`** (merging, preserving other keys) — matches what the CLI does, keeps both in sync.
- **OpenCode Go has nothing to refresh** — it's a long-lived API key, so a 401 means revoked/rotated and Agent Trace asks the user to run `opencode auth login`.

## Critical gotchas

- **`MenuBarExtra` label rendering is severely limited.** It reliably renders an `Image` + one `Text` and **silently drops** additional sibling views, `ForEach`, nested stacks, and inline-Image-in-`Text`. The label is therefore drawn as a single template `NSImage` in `App/MenuBarLabel.swift` (gauge glyph + per-provider text + SF Symbol locks composited by hand). Do not try to rebuild it with SwiftUI views — it will only show the first token. The label is re-evaluated on every store change, so `MenuBarLabel.image` returns the cached image unless the tokens or menu-bar font size changed; it draws via a drawing handler (not the deprecated `lockFocus`) so the cached image stays sharp at any display scale.
- Keep provider credential caches sensitive to token rotation and account switches. Never refresh credentials owned by another CLI.
- **SwiftPM resource bundle + codesign.** `build-app.sh` copies `AgentTrace_AgentTrace.bundle` into `Contents/Resources/` and signs inner-bundle-first. Older SwiftPM emits it flat with no Info.plist, so the script **injects a minimal one** at the bundle root; Swift 6.4+ emits a standard `Contents/` layout, where the plist goes in `Contents/` only if missing — a root Info.plist there is unsealed content codesign rejects. Logos are **not** loaded via `Bundle.module` (its accessor `fatalError`s in a packaged app because it only looks at the bundle root); `Logo` in `Views/Support.swift` locates the bundle by hand and caches each image. The `.icns` and `LSUIElement`/`CFBundleIconFile` are also assembled in `build-app.sh` (there is no committed Info.plist for the app).
- **Rate limiting.** `UsageStore.refresh(force:)` throttles non-forced refreshes (open + the configurable refresh timer) to once per 30s; only the ↻ button passes `force: true`. The shortest interval offered in Settings is 1 min, well above the 30s throttle.

## UI conventions

Native macOS look, set by the user: stock SwiftUI controls only (`GroupBox`, `ProgressView`), **no custom colors** (system semantic colors only: usage bars are tinted green < 50%, yellow < 75%, orange < 90%, red otherwise), official provider logos as template-tinted PDFs. Usage bars and labels read as **used** (e.g. "100% used" = consumed, bar full). `Package.swift` pins Swift 5 language mode to avoid strict-concurrency friction.

## Scheduling from a T3 Code chat

When the user asks to schedule a message in the current chat, use Agent Trace's
CLI with `--here`. It reads `T3CODE_THREAD_ID` from the chat process and targets
the primary T3 environment. Use `.build/debug/AgentTrace` after `make test` or
`make start`'s bundled binary. Send the actual message in a JSON array on stdin
via `--schedule batch --here --file - --json`. Generate one UUID as `requestID`
per message and reuse it if retrying the same submission. For example:

```json
[{"requestID":"7204b44a-92a9-4dc2-9838-399f7606027f","prompt":"Review the deployment logs.","triggerType":"atTime","at":"2027-01-05T09:00:00-06:00"}]
```

Resolve relative times in the user's timezone. Report the saved message,
trigger, destination, and ID after creation. Use `--schedule list --here --json`
to look up schedules and `--schedule reschedule <uuid> --at <ISO8601> --here --json`
to move a pending schedule to a fixed time. Pause, resume, and cancel also accept
`--here`. For quota resets use `triggerType: "onQuotaReset"`. For dependencies
use `triggerType: "afterItem"` and `afterItem: "<schedule UUID>"`.
Agent Trace must be running for unattended dispatch.


## Continue a T3 chat on another Codex account

Treat “continue this on Codex Secondary” and “switch back to Ty’s MacBook”
as requests to continue the current work on the selected account. A quota-blocked
chat cannot initiate its own handoff. From a working chat on the destination
account, the user can say “Pick up <source thread link> here” or attach a
screenshot of the blocked thread or session with its title visible. A pasted
title also works. Use the source thread and the working chat as the destination.
For context extraction alone, return the brief without starting another run.

For a screenshot or pasted title, search both T3 environments by the visible
title. For the local secondary environment, use `t3 thread list` with its
`--base-dir` and the relevant project. Use any visible project, account, branch,
timestamp, or message excerpt to distinguish matches. Read the matched thread
to confirm it before continuing. Ask for a distinguishing detail only if there
is no unique match. Use the screenshot to identify the thread and retrieve the
full context from T3.

1. Read the source thread and the checkout before dispatching. Use T3's thread
   read tool with the source environment, or local `t3 thread show <id> --json`
   with explicit `--base-dir "$HOME/.t3"` for the local primary source or
   `--base-dir "$HOME/.t3-secondary"` for the local secondary source. This read
   requires the T3 runtime and thread access, with no Codex turn on the source
   account. Capture
   the latest user goal, constraints, decisions, current branch and HEAD, local
   changes, checks already run, blockers, and the next concrete action. Include
   the source thread link when available. Keep credentials and raw tool dumps
   out of the brief.
2. If both account instances are available in the source T3 environment, use
   the same thread only after confirming that the destination instance
   represents the requested login and that T3 can continue the thread with
   that instance. Preserve the thread's modes. The separate local primary and
   secondary environments use different thread IDs.
3. For “pick up here,” verify the working chat is on the requested account and
   its checkout matches the source. Once the source turn is idle or failed,
   continue the task directly in the working chat using the brief. If a new
   destination thread was requested, match the source checkout to the
   destination project's exact workspace root. List projects with
   `--schedule projects --json` and add `--secondary` for Codex Secondary.
   Once the source turn is idle, submit the brief as the prompt in an Agent
   Trace batch item with `targetType: "t3NewThread"`, the destination
   `projectID`, `sharedCheckout: true`, and `providerID: "codex-secondary"`
   or `"codex"`. Use `triggerType: "atTime"` with the current ISO8601 time
   for immediate eligibility, or the trigger requested by the user. Use a
   fresh `requestID` and reuse it on retries. If there is no exact checkout
   match, provide the brief and report which checkout needs to be registered.
4. Confirm the destination account, schedule ID, and checkout. Report the
   destination thread link once T3 has created it. A saved schedule is pending
   work until Agent Trace dispatches it.
