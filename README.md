<h1 align="center">Agent Trace</h1>

<p align="center">
  A minimal macOS menu-bar app that shows your <b>5-hour</b>, <b>weekly</b>, and <b>monthly</b> usage
  limits for <b>Claude Code</b>, <b>Codex</b>, <b>OpenCode Go</b>, and <b>Antigravity</b>.<br>
  Tracks T3 Code sessions and can alert you when they need input, finish, or fail.
</p>

<p align="center">
  <sub>macOS 26+ · SwiftUI <code>MenuBarExtra</code> · menu-bar only (no Dock icon)</sub>
</p>

<p align="center">
  <a href="https://github.com/ty-hal/agent-trace/releases"><img src="https://img.shields.io/github/v/release/ty-hal/agent-trace?sort=semver&display_name=tag&label=release&color=2dba4e" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white" alt="macOS 26+">
  <img src="https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white" alt="Swift 5">
</p>

<p align="center">
  <img src="docs/popover.png" alt="Agent Trace popover showing Codex and Antigravity usage" width="320"><br><br>
  <img src="docs/menubar.png" alt="Agent Trace menu-bar label" width="290">
</p>

## What it does

- Reads the credentials the `claude`, `codex`, and `opencode` CLIs already store,
  so there's nothing to log into.
- Shows each provider's rolling 5-hour and 7-day windows — plus a monthly one
  where the provider has it — with a percentage and an optional reset countdown.
- The menu-bar label shows each provider's logo and current 5-hour usage (e.g. `26%`) at a glance.
- Refreshes on launch, on a configurable interval (default 5 min), and on demand.
- Settings (⌘,): launch at login, refresh interval (presets or a custom value),
  per-provider show/hide, and a toggle for the reset countdown.

## How usage is fetched

| Provider    | Credentials                                                                                 | Endpoint                                 |
| ----------- | ------------------------------------------------------------------------------------------- | ---------------------------------------- |
| Claude Code | login Keychain item `Claude Code-credentials` (falls back to `~/.claude/.credentials.json`) | `GET api.anthropic.com/api/oauth/usage`  |
| Codex       | `~/.codex/auth.json`                                                                        | `GET chatgpt.com/backend-api/wham/usage` |
| OpenCode Go | `~/.local/share/opencode/auth.json` (or `OPENCODE_API_KEY`)                                 | `GET opencode.ai/zen/go/v1/usage`        |
| Antigravity | Signed-in Google Antigravity CLI at `~/.local/bin/agy`                                      | `agy usage --json`                       |

Claude tokens are **not** refreshed by Agent Trace (the CLI rotates them); if the
session is expired it asks you to run `claude`. Codex tokens are refreshed and
written back to `auth.json`, matching what the CLI does. OpenCode Go uses a
long-lived API key, so there is nothing to refresh.

Antigravity has two separate quota pools, shown in one card: Gemini models, and a
shared Claude/GPT pool (Claude Opus/Sonnet). The menu-bar value summarizes Gemini usage.

OpenCode Go's limits are dollar caps — $12 per 5 hours, $30 weekly, $60 monthly —
so its card shows a third **Monthly** bar. Claude and Codex have no monthly cap
and keep two bars.

## Install

Build from source with the commands below or check [Releases](https://github.com/ty-hal/agent-trace/releases) for packaged builds.

## Build & run

```bash
make start     # builds build/Agent Trace.app (ad-hoc signed) and launches it
make install   # copies it to ~/Applications and relaunches (use this for Launch at login)
make test      # runs Swift Testing with Command Line Tools
make capture   # renders popover/menubar/settings PNGs to artifacts/latest/
```

For development you can also just `swift run`.

> The first launch reads the Claude Keychain item; approve **Always Allow** once.
> The build is ad-hoc signed so the grant persists across launches.

## Compose a scheduled message

Resize the window or use the green full-screen button. Switching apps keeps the draft open. Press Command-Return to schedule or save, and Command-W to discard the draft.

Paste an image with Command-V or select **Attach Image or Audio…**. Agent Trace inserts a local file path at the cursor. Delete the line to remove it. The receiving agent needs access to this Mac and a suitable reader for the file. Webhooks cannot use local attachments. Saved copies stay in `~/Library/Application Support/Agent Trace/Attachments` for later dispatch and follow-ups. Delete them manually when no longer needed.

## Schedule messages with a second Codex subscription

Keep the primary T3 Code environment as it is. Sign in to a separate Codex home with your second subscribed email.

```sh
mkdir -p -m 700 "$HOME/.codex_secondary"
env CODEX_HOME="$HOME/.codex_secondary" codex login --device-auth
```

Use a private browser window to open the device sign-in page. If your account has device sign-in disabled, run `env CODEX_HOME="$HOME/.codex_secondary" codex login` for browser sign-in. The secondary home needs file-based credential storage, which you can set with `cli_auth_credentials_store = "file"` in its `config.toml`.

From this repo, start the loopback-only secondary environment and leave it running while messages are scheduled.

```sh
./Scripts/t3-secondary.sh
```

The launcher uses the primary Codex home for global Markdown instructions (including `AGENTS.md` and its companion files), rules, skills, `config.toml`, hooks, and keybindings. Edits to the primary files and additions inside the shared rules and skills directories are visible to both accounts. New top-level instruction files are linked on the next launcher run. Existing secondary setup files are saved under `~/.codex_secondary/setup-backup.*/`. Run `./Scripts/t3-secondary.sh share-setup` to apply this to an existing installation, then start a fresh Codex session to load the setup. Each account keeps its own credentials, sessions, plugin runtime data, and databases. The shared configuration must use a login and credential storage setup compatible with both accounts.

In another terminal, run `./Scripts/t3-secondary.sh pair` and open the T3 desktop pairing link. Add each project you want to use once, either in the paired environment in T3 Code or with:

```sh
t3 project add --base-dir "$HOME/.t3-secondary" /absolute/path/to/project
```

In Agent Trace, pick the second account and choose a **Secondary T3** thread or start a thread in a **Shared checkout**. Pending messages are bound to that environment and login. If you previously scheduled a secondary T3 message, edit it and choose the target in the new environment.

For batch scheduling, list secondary project IDs with `AgentTrace --schedule projects --secondary --json` and set `providerID` to `codex-secondary` in the batch. Set `"repeatOnReset": true` on a batch item with `"triggerType": "onQuotaReset"` to retry after a confirmed T3 usage-limit failure. Completed runs and other failures stop the schedule. Keep Agent Trace running for unattended dispatch. It starts the secondary T3 runtime when a due message needs it. Restart the secondary runtime after changing its Codex login.

## Continue work when an account runs out of quota

When a chat is blocked by quota, start a chat on the account that still has
usage and open the same project checkout. Paste the blocked chat's link or
title, or attach a screenshot with the thread title visible, and say **“Pick
up this thread here.”** A visible project or branch helps if titles repeat.
The working chat reads the source history
through T3 and continues directly from the same files and local edits. The
blocked account does not need another Codex turn.

Before quota runs out, you can also ask **“Continue this on Codex Secondary”**
or **“Switch back to Ty's MacBook”** from the original chat. Agent Trace can
dispatch a brief into a new thread when both accounts use separate local T3
environments and the checkout is registered in both.

Ask **“Extract a handoff from this thread”** to get the brief by itself. It
includes the goal, decisions, checkout state, checks, blockers, and the next
action. The [agent instructions](AGENTS.md#continue-a-t3-chat-on-another-codex-account)
describe the account and checkout checks for both directions.

## Share a PR checkout between Codex accounts

Keep the main checkout for setup and baseline checks. Use one Git checkout per PR branch and register its exact root as a project in both T3 environments. Use `git worktree list` to locate a checkout you already have.

```sh
t3 project add /absolute/path/to/feature-checkout
t3 project add --base-dir "$HOME/.t3-secondary" /absolute/path/to/feature-checkout
```

Agent Trace offers one **Shared checkout** target for folders registered once in each environment. Pick either Codex account and schedule the message. For batches, use the project ID from the selected environment, set `"sharedCheckout": true` on a `t3NewThread` item, and omit `worktreeBase` and `branch`. Same-thread follow-ups inherit the parent checkout when dispatched.

Agent Trace checks the saved checkout, Git branch and T3 environment before dispatch. It pauses a schedule if the checkout changed and waits for the previous guarded run to finish before sending another message to that checkout. Other checkouts can proceed. If T3 stops responding before Agent Trace saves a run ID, inspect the turn in T3 and confirm it is idle before using `AgentTrace --schedule release-checkout <uuid> --confirmed-idle`. This releases the hold and does not resend the message.

Manual T3 threads should use **Local** mode in the registered project. Coordinate edits, staging, commits, and branch switches with the scheduled writer. Agent Trace can coordinate shared-checkout schedules in its running scheduler. Legacy schedules, manually started turns, and other editors can still write to the folder.

## Release process (notarized) & Homebrew

Bump `APP_VERSION` in `Scripts/build-app.sh`, then:

```bash
./Scripts/release.sh                                                    # signs, notarizes, staples, zips
gh release create v1.13 build/AgentTrace-1.13.zip --repo ty-hal/agent-trace --generate-notes
```

The release script uses the local `runway-notary` notarytool keychain profile.
To enable automatic Homebrew updates, set the `HOMEBREW_TAP_REPOSITORY` repository variable
to the tap that hosts `Casks/agenttrace.rb` and configure the `HOMEBREW_TAP` secret.

## Adding another provider

The app is intentionally modular. To support a new app:

1. Add a type conforming to `UsageProvider` in `Sources/AgentTrace/Providers/`,
   implementing `fetchUsage() -> ProviderUsage` (a `fiveHour` and `weekly`
   `UsageWindow`).
2. Drop its logo PDF in `Sources/AgentTrace/Resources/` and reference it via
   `logoResource`.
3. Append it to `ProviderRegistry.all`.

Everything else (refresh loop, UI, menu-bar label) picks it up automatically.

## Layout

```
Sources/AgentTrace/
  App/        AgentTraceApp.swift        MenuBarExtra + accessory policy
  Core/       UsageModels, UsageProvider, ProviderRegistry, Keychain
  Providers/  ClaudeProvider, CodexProvider, OpenCodeProvider, AntigravityProvider
  Store/      UsageStore, AppSettings    refresh loop + state, preferences
  Views/      MenuView, ProviderCardView, UsageBarView, SettingsView, Support
  Resources/  claude, codex, opencode, antigravity (.pdf)   official logos (template-tinted)
```

## Credits

Agent Trace originated from [saadjs/Runway](https://github.com/saadjs/Runway).

## Optional local conversation archive

Install the macOS LaunchAgent for daily conversation backups. See the [setup and recovery guide](Scripts/agent-history/README.md).

## Testing unattended dispatch

In Settings → Sessions, **Pause scheduled sends** holds automatic dispatch while
leaving active runs and manual Run Now actions available. Resuming evaluates
overdue messages immediately. The setting applies to the running app. Quit older
copies before running a new build against your real queue.

Run these checks from the repository root to cover both login environments and
concurrent CLI clients.

```sh
env -u CODEX_HOME make test
CODEX_HOME="$HOME/.codex_secondary" make test
python3 Scripts/check-queue-concurrency.py
```

The last command starts 16 independent CLI processes against one temporary queue.
It compares acknowledged request IDs with the stored IDs, retries all requests,
and checks that a changed trigger under an existing ID is rejected. The messages
are paused fixtures with a future date. The script never launches a dispatcher.
An optional first argument selects a different AgentTrace binary.

### Timing and receipts

Use `--schedule doctor --here --json` for read-only routing diagnostics. The
current thread must match one environment and an enabled provider instance.
The doctor reads local projections and does not start a T3 server. An empty
blocker list does not prove that a server is currently listening.

For a batch, choose a trigger according to the intended behavior.

- `onQuotaReset` can send early when fresh capacity is available below 95% used.
- `strictReset` requires an ISO 8601 `at` value and waits until that time plus
  `bufferSeconds` (60 by default). It also requires available quota.
- `atTime` sends at the requested time. Set `waitForQuota` to true to require
  capacity too. The equivalent in Settings for a message is **At or after time,
  with available quota**.
- `afterItem` with `sent` means accepted. With `threadCompleted` it waits for
  the original run to succeed. With `threadSettled` it accepts any terminal
  outcome. A missing run receipt cannot prove completion.

Scheduled T3 messages use the local CLI with JSON output. If the thread needs
an answer or its question state cannot be checked, dispatch pauses. Resolve
the question in T3 before resuming the schedule. A completed run alone does
not establish that code checks passed.

Quota-gated sends require a successful observation no more than two minutes
old. A hidden account with pending work can still refresh. A confirmed usage
limit can rearm a repeating item for the latest exhausted window, with a
five-minute fallback when the reset is unknown. Automatic retries are bounded
to four total attempts and a fourteen-day retry window.

### Queue storage and migration

New installations use an Agent Trace-owned SQLite database. Existing JSON
queues keep working with a cross-process lock. Migration is opt-in. Quit every
copy of Agent Trace, stop older CLI writers, then run the current binary with
`--schedule migrate --confirmed-quit`. Migration verifies the imported rows,
keeps the original bytes in `continuations.json.pre-migration`, and replaces
the JSON queue with a marker. Do not run a previous build after migration.

For rollback before any new writes, quit all copies, move the SQLite database
aside and restore the backup as `continuations.json`. After new writes,
reconcile pending items and receipts first to avoid replaying accepted work.
If interrupted after the marker was written but before the database appears,
restore the backup before retrying. Never delete the only copy of a queue.

### Preview and reconcile

Add `--dry-run` to a batch command to validate a submission without writing
the queue. The summary omits prompts. It cannot reserve a destination or
guarantee that a thread will still be idle at dispatch.

An interrupted send can leave a claim with an unknown outcome. Inspect
`--schedule list --json` locally and compare the claim with the actual T3
run. After confirming the exact message, use
`--schedule reconcile <schedule-uuid> --run <run-id> --confirmed-match`.
This records the receipt without sending anything. Confirming the wrong run
can release a dependency, so never select a run solely by its timestamp.

For a failed Codex session, **Review recovery** prepares a brief for the other
account. Both projects must refer to the same Git checkout. Review the changed
paths, enter the goal, decisions, checks and next action, then schedule or copy
the brief. The read-only CLI form is
`--recovery <source-provider> <thread-id> <run-id>`. It requires an idle
checkout. It does not transfer transcripts or credentials.

See [workflow evaluation](docs/workflow-evaluation.md) for the local audit
format and offline comparison commands.
