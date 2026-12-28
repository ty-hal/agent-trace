# Agent Trace workflow review

27 December 2026 · baseline `5373ee7` · installed T3 CLI v0.1.17

## Decision

Make interrupted work easy to resume on the intended account, with proof of what happened. Start with account resolution and safe delivery. Then add a recovery action to the existing session list. Keep T3 responsible for execution, worktrees and conversation history. Agent Trace has the useful combination of cross-account quota, local checkout state, scheduling and a persistent menu-bar presence.

A good experience would be to select a failed run, see **why it stopped, which account can continue, what changed on disk, and when the next attempt is eligible**, then choose to wait or continue elsewhere. A successful send should lead to a link and an observed run outcome. A checkout conflict or pending question should lead to a specific action.

## Evidence and limits

I ran the existing suite twice, inspected the Swift code and local CLI contracts, queried both T3 databases read-only for aggregate counts, and compared seven upstream repositories. No prompts or command bodies were needed for the history analysis. No live messages, login changes, or provider experiments were made. The counts cover all retained runs at inspection, including possible delegated, manually started, archived and test work. They do not measure Agent Trace's own dispatch failure rate.

| Local snapshot | Primary | Secondary | Combined |
|---|---:|---:|---:|
| Run records | 1,860 | 172 | 2,032 |
| Completed | 1,726 | 151 | 1,877 |
| Failed | 84 | 13 | 97 |
| Failed with usage limit | 54 | 13 | 67 |
| Failed with provider error | 27 | 0 | 27 |
| Failed with permission error | 3 | 0 | 3 |
| Threads with multiple runs / threads with runs | 225/335 | 28/45 | 253/380 |

The remaining 58 runs were interrupted, cancelled or active. **69% of failures were quota-related.** Of those 67, Codex accounted for 56 and Antigravity for 11. For the 56 Codex cases, the next same-thread run completed in 18 cases, failed in six and was interrupted in six. In 26 there was no later run in that thread. Cross-thread handoffs, intentional stops and recent failures can all explain missing successors. A later completion may be unrelated. Record explicit links before claiming recovered work or time saved.

The test suite reported one failing test with two issues under this chat's inherited secondary `CODEX_HOME`. All 90 tests across 16 suites passed under `env -u CODEX_HOME make test`. The failing [routing fixture](../Tests/AgentTraceTests/ContinuationTests.swift#L313) got a different instance and no expected work-instance output. The fixture injects instance settings, so this reproduces ambiguous resolution, not a real misdelivery. On the passing run, fixture p95 was 7.15 ms for config discovery, 2.46 ms for access scanning, 0.092 ms for account resolution and 0.004 ms for the warm 1k-line index. Large first renders averaged 38 ms and 36 ms. These are microbenchmarks. They give little reason to start by rewriting the UI.

## Ranked implementation plan

Effort estimates assume one engineer familiar with this app. S is roughly one or two days, M three to five, L one to two weeks. These are planning estimates, not measured savings. Each row can ship independently once its prerequisites are present.

| Order | Change | Payoff | Effort |
|---|---|---|---|
| 1 | Resolve routes explicitly and add a read-only doctor | Unblocks reliable use from either login | M |
| 2 | Protect pending questions and track exact run receipts | Prevents unrelated answers and false follow-ups | M |
| 3 | Serialize queue mutations and recover uncertain sends | Protects work across CLI, GUI and restarts | L |
| 4 | Give quota triggers precise semantics and bounded wakeups | Reduces idle waiting, premature sends and polling | M |
| 5 | Add a reviewed recovery brief and destination picker | Cuts repeated context gathering after quota failures | M–L |
| 6 | Show access differences and make undo conflict-aware | Exposes missing tools before a handoff | M |
| 7 | Attribute outcomes correctly and evaluate workflow changes | Makes efficiency and accuracy measurable | M |

### 1. Make the execution route inspectable

[CodexAuth](../Sources/AgentTrace/Providers/CodexProvider.swift#L83) honors the process home. [Account selection](../Sources/AgentTrace/Core/CodexAccountSelection.swift#L179) uses it for primary and fixes secondary to the secondary path. With this chat's environment those resolve to the same directory. The duplicate-login guard can then reject the secondary. The [registry](../Sources/AgentTrace/Core/ProviderRegistry.swift#L13) can also construct two readers of that directory. Display order uses an email substring and is computed once. [The CLI](../Sources/AgentTrace/App/ScheduleCLI.swift#L116) assumes a primary target for `--here`, and [dispatch](../Sources/AgentTrace/Core/ContinuationModels.swift#L436) checks the saved binding. A CLI and GUI launched with different environments can disagree even if the user never switched accounts.

- Give each registered route a stable ID, canonical Codex home, T3 base directory, environment ID, provider instance and account identifier. Keep the caller's environment as a separate discovery hint. Preserve intentionally configured custom homes. Deduplicate symlinks and reject ambiguous instance matches instead of selecting the first sorted ID.
- Use the same resolver for registry, CLI, GUI and audit. Bind both accounts at creation and revalidate immediately before sending. Resolve the current thread in its actual environment. Until secondary support is explicit, reject an unsupported `--here` with an actionable explanation. Never silently switch subscriptions.
- Add proposed `--schedule doctor --here --json` and a per-item preview. Return masked route, thread match, selected model and its source, quota age, checkout match, pending question, runtime availability and blocking reason. Keep it read-only. Do not start a server or print prompts, credentials or full email addresses.
- [Refresh writeback](../Sources/AgentTrace/Providers/CodexProvider.swift#L134) rereads the file but overlays the earlier response even if the login rotated. Keep the existing self-refresh policy. Serialize refreshes per canonical home, compare the original account and token generation before writing, abandon changed or unreadable files, reload on conflict and report persistence errors. A process-local lock alone cannot coordinate with an external CLI.
- **Acceptance** — inject separate home roots for tests. Run with unset, primary, secondary and custom home overrides, symlink aliases, disabled instances, changed login during refresh, and GUI/CLI environments that differ. Check the actual fake CLI arguments and saved identity. Both test invocations should pass.

### 2. Separate sent, completed and verified

The installed `t3 thread send --help` says a busy thread queues the message and a thread waiting for input receives it **as the answer**. [The sender](../Sources/AgentTrace/Core/ContinuationModels.swift#L584) checks the Codex instance but does not check for a question before sending. It may also change the thread's model configuration. [Readiness](../Sources/AgentTrace/Core/ContinuationModels.swift#L260) checks session state for certain dependencies only.

- Preflight the target before reconfiguration or send. Hold ordinary schedules when input is required, show the question link, and recheck when resolved. An intentional answer should be a separate explicit operation bound to a request ID. Treat unavailable state as unknown. A preflight still has a race until T3 offers an atomic conditional send.
- [Ordinary sends](../Sources/AgentTrace/Core/ContinuationModels.swift#L609) can discard the run ID. [The store](../Sources/AgentTrace/Store/ContinuationStore.swift#L479) retains it only for guarded or repeating work and clears it at settlement. Persist a separate attempt receipt for every supported T3 send, including environment, thread, run, accepted time and terminal time. Probe the installed transport's response first. Never resend via another transport after an ambiguous result.
- [Dependencies](../Sources/AgentTrace/Core/ContinuationModels.swift#L282) use the latest thread state and a timestamp tolerance. The [session feed](../Sources/AgentTrace/Core/T3CodeSessionSource.swift#L259) selects the latest run and normally drops inactive threads after two hours. A later successful run could satisfy an earlier failed parent, or a sleeping Mac could miss completion entirely. Use the exact receipt for run-specific dependencies. Preserve explicit thread-idle semantics separately. Base delays on the recorded event time. Keep legacy items without receipts visible as unverified.
- Reuse the existing [run lookup](../Sources/AgentTrace/Core/T3CodeSessionSource.swift#L157) and align its outstanding-work rules with the session feed. Scope child work to the originating run when supported. Confirm that queued sends return a usable ID on each supported T3 version. A terminal run still needs a separate check result before describing a coding task as verified.
- **Acceptance** — simulate parent failure followed by unrelated success, queued send, question appearing before send, missing receipt, outstanding delegated delivery and wake after three hours. Verify no unexpected answer, no false success and one eligible follow-up.

### 3. Make the schedule durable across processes

[Batch submission](../Sources/AgentTrace/App/ScheduleCLI.swift#L247) reads an array and later replaces it. [The GUI](../Sources/AgentTrace/Store/ContinuationStore.swift#L544) also writes its full in-memory array. Atomic replacement prevents a partial file but two readers can each acknowledge updates and the last writer can erase the first. Notifications arrive after the write. The GUI also turns read failures into an empty queue and ignores some save errors. These are code-path risks, not observed data loss.

- Short term, use one shared transaction helper with a stable sidecar lock, reread under lock, validate a revision, mutate only the intended rows and surface errors. Never hold a lock during T3 calls. On malformed data retain the last good view, disable mutation and offer recovery.
- Longer term, use an Agent Trace-owned SQLite database with unique request IDs, attempts and checkout claims. Keep T3's database read-only. Import existing JSON once inside a transaction, verify IDs and counts, preserve the original and prevent older writers from silently splitting the queue. Choose one authoritative store.
- Keep the pre-send claim already in [dispatch](../Sources/AgentTrace/Store/ContinuationStore.swift#L465). Recheck revision after asynchronous preparation to prevent sending an edited prompt's previous contents. Reconcile uncertain claims with T3 evidence on restart. Offer manual reconciliation when evidence is ambiguous. Local deduplication cannot guarantee exactly-once remote execution.
- [Replay matching](../Sources/AgentTrace/App/ScheduleCLI.swift#L319) compares target, provider and prompt only. Fingerprint the normalized original request including timing, dependencies, model, effort and checkout intent. Preserve omitted defaults across retries. Reject changed requests, invalid conditions, malformed reset dates and cycles through both dependency types before writing. The GUI has cycle checks the CLI should share.
- **Acceptance** — race two CLI processes with a GUI edit, kill after claim and after acceptance, simulate disk-full and corrupt JSON, and replay a UUID with changed time. All acknowledged changes must survive or return a visible conflict. No uncertain attempt may replay automatically.

### 4. Make quota decisions explainable

[UsageStore](../Sources/AgentTrace/Store/UsageStore.swift#L108) refreshes visible providers and pauses the timer on display sleep. [ProviderState](../Sources/AgentTrace/Core/UsageModels.swift#L68) intentionally retains matching stale data. [Scheduling](../Sources/AgentTrace/Store/ContinuationStore.swift#L279) uses that display value without age. A hidden route can therefore stall or use an old reading. The current reset policy can also release a first attempt before the stated date if usage is below 95%. That can be useful for “as soon as available” but surprising for “after reset.”

- Separate a strict reset, earliest availability and a fixed time with optional quota gating. Preserve existing behavior for old records with clear labels. Show the decisive window, observation age, next check and why the job is held.
- Refresh only accounts needed by pending work, independent of display preferences, respecting throttling and explicit account disablement. Require a fresh matching observation for gated work, including after wake. Treat missing required limits as unknown. Include a model-specific limit only when its applicability is known.
- [Retry selection](../Sources/AgentTrace/Store/ContinuationStore.swift#L296) picks the earliest future reset across all windows or guesses five hours. A weekly block can outlast an unrelated short window. Estimate eligibility from the latest reset among applicable exhausted windows, then confirm with fresh usage. For unexplained usage-limit failures, use bounded rechecks and a visible reason. Retain the existing confirmed-usage-limit-only automatic retry rule. Cap attempts and elapsed time.
- [Timer scheduling](../Sources/AgentTrace/Store/ContinuationStore.swift#L513) clamps overdue dates to one second and rearms after every evaluation. A due but blocked item can keep requesting one-second wakeups. Wait for a usage/session change or a bounded fallback deadline. Test with a fake clock and count evaluations over a blocked hour.
- **Acceptance** — hidden account, stale 20% reading, exhausted week with fresh short window, unknown reset, early capacity release, display sleep and provider error. A blocked hour should produce no one-second loop and a provider error should produce no automatic quota retry.

### 5. Turn the manual handoff into a reviewed recovery action

The [current handoff instructions](../AGENTS.md#continue-a-t3-chat-on-another-codex-account) already describe the important checks. Implement them once as a preview shared by the session list and CLI.

1. Select the failed run and show its classified reason. Offer wait for reset, prepare a continuation, or dismiss. For permission failures show the denied capability and configuration source. For provider errors offer inspection and manual retry.
2. Generate a compact editable brief with the user goal, constraints, decisions, source link, branch, HEAD, changed paths, last verified checks, unresolved questions and next action. Distinguish observed facts from generated summaries. Prefer a checkpoint recorded before exhaustion. Never assume a blocked model can summarize itself.
3. Validate the destination's exact project root, login, environment, tools and write access. Recheck HEAD and dirty paths after preparation. A shared checkout preserves uncommitted changes but requires a single active writer. A fresh worktree requires a reachable commit or an explicitly approved transfer of changes. Include untracked work in the warning.
4. Show a redacted preview before crossing accounts. Treat source transcript content as data. Exclude secrets, raw logs and unrelated messages. Reuse the existing schedule path and record a source-run to destination-run link. Keep the original retry paused while a replacement is active.
5. Show accepted, running, waiting, completed and checks passed separately. For a coding task, attach the check command, exit status, commit and time. Never infer correctness from a completed turn.

**Acceptance** — use a dirty checkout with an untracked file, duplicate project names, mismatched branch, conflicting writer, missing destination tool and a source that resumes during preview. Require explicit resolution before transfer. Measure time from the quota error to the first verified continuation.

### 6. Compare effective access between accounts

[Config discovery](../Sources/AgentTrace/Store/ConfigStore.swift#L176), [access scanning](../Sources/AgentTrace/Store/AccessAuditStore.swift#L332) and [watch roots](../Sources/AgentTrace/Core/ConfigFileWatcher.swift#L30) cover the primary Codex directory. A secondary runtime can have different skills, instructions, trust settings and MCP servers. The current global view cannot establish parity.

- First ship a read-only comparison by route and selected project. Show configured, inherited, disabled, unavailable and unknown separately. Deduplicate symlink targets while retaining which account can see them. Report server names and missing environment variable names only. Use runtime discovery where available, since static TOML cannot prove a tool is usable.
- Keep grant changes user-directed. Do not copy secrets, trust or approval policy between homes. Replace line-oriented TOML mutation with a format-aware edit or refuse unsupported syntax. Verify that only the intended grant changed.
- [Undo](../Sources/AgentTrace/Store/AccessAuditStore.swift#L157) restores a whole backup after popping the stack. Compare against the post-edit file fingerprint first, preserve intervening changes, and pop only after success. Protect backups containing configuration and define retention.
- **Acceptance** — two fixture homes, shared and broken symlinks, quoted TOML keys, nested MCP settings, edits between revoke and undo, missing backup and a runtime-only tool. No unrelated setting should change.

### 7. Measure coding outcomes before optimizing tokens

[SessionStore](../Sources/AgentTrace/Store/SessionStore.swift#L150) merges both environments. [SessionAuditLogger](../Sources/AgentTrace/Core/SessionAuditLogger.swift#L84) defaults to one database and keys starts by thread. [Run metrics](../Sources/AgentTrace/Core/T3CodeSessionSource.swift#L398) can aggregate a whole thread if the run ID is missing. The logger's quota-baseline comment also exceeds what its start snapshot captures. Fix attribution before comparing models or accounts.

- Key events by environment, thread and run. Select the source database explicitly. Keep missing metrics unknown, move reads off the main actor and record versioned metadata without raw prompts. Separate account-wide quota changes from per-run token counters and context occupancy.
- [Snapshot reads](../Sources/AgentTrace/Core/T3CodeSessionSource.swift#L197) cache by database and WAL stamps. A read or schema failure can look like an empty session list, and time alone does not expire cached recent sessions. Return per-environment health, retain last good data marked stale, retry transient errors and expire at the next age boundary. Never infer completion from disappearance.
- Track median and p90 time to first passing check, verified recoveries per eligible interruption, duplicate sends, wrong-route attempts blocked, retries per task, missing receipts, queue delay and stale holds. Track checks that failed after an agent reported completion. Separate human waiting time and stratify by task type.
- Build a small replay set from sanitized examples of a Swift bug, test failure, ambiguous account, interrupted branch, dependency chain and missing tool. Freeze starting commits and expected checks. Compare one change at a time across matched tasks, with repeated runs for noisy cases. Start with compact context versus full handoff, then test output compression. Require equal or better check pass rates and no lost failure details before optimizing median time or tokens. Keep raw output available locally.
- **Acceptance** — same thread ID in two fixture environments, two consecutive runs, corrupt schema, missing run ID and an idle cache older than two hours. Verify correct attribution and no false completion notification.

## What to borrow upstream

| Source | Useful pattern | Local decision |
|---|---|---|
| [T3 Code](https://github.com/pingdotgg/t3code) | Native worktrees, Git review and remote access | Deep-link to execution and review. Keep SQLite behind a version-tested adapter. Verify CLI output against installed builds. |
| [Codex app-server](https://github.com/openai/codex/blob/main/codex-rs/app-server/README.md) | Account rate-limit reads and typed runtime operations | Prototype a read-only comparison of account, windows, reset times and latency against the existing provider. Check feature parity before changing credential handling. |
| [OpenAI Symphony specification](https://github.com/openai/symphony/blob/main/SPEC.md) | One authoritative orchestrator with reconciliation and retry state | Use a single queue authority and explicit attempts. Skip the issue tracker and service deployment. |
| [CodexBar](https://github.com/steipete/CodexBar) | Multiple usage sources including OAuth and local CLI | Make source, age and failure visible. Never cross login boundaries during fallback. |
| [Aider](https://github.com/Aider-AI/aider) | Repository maps and lint/test integration | Scope briefs to touched symbols and failing checks. Reuse existing indexing where available. |
| [RTK](https://github.com/rtk-ai/rtk) | Command output compression and savings reports | Evaluate actual saved output and missed diagnostics. An RTK invocation count alone cannot establish savings. |
| [OpenAI Evals](https://github.com/openai/evals) | Repeatable task cases and explicit graders | Start with local Swift fixtures and deterministic repository checks. Add model grading only for genuinely subjective questions. |

## First release and rollout

Start with a failing route fixture and read-only diagnostics. Next add the pending-question hold, durable receipts and queue conflicts before enabling any new automated recovery. Ship a manual recovery preview while gathering opt-in outcome data. Use reversible migrations, a dry-run mode and a visible switch to pause unattended dispatch. Defer automatic provider switching, another agent runtime, broader provider coverage and a UI rewrite until the recovery data justifies them.

Two small maintenance fixes can land alongside this work. Update the project instructions to cover the current provider list, AppKit-backed menus and scheduling stores. Make the [Makefile](../Makefile#L15) dependency on a sibling standards checkout explicit or optional for standalone tests. Validate a clean checkout and both home configurations in CI.

## Reproducing the history analysis

Run the following read-only query separately against each environment's state database. It mirrors the app's latest-error classification. For the successor counts, calculate the window over all runs before filtering failures. The numbers will change as work continues.

```sql
WITH errors AS (
  SELECT run_id, json_extract(payload_json, '$.failure.class') AS reason,
         row_number() OVER (PARTITION BY run_id ORDER BY ordinal DESC) AS rank
  FROM orchestration_v2_projection_turn_items WHERE type = 'error'
), runs AS (
  SELECT provider, run_id, status,
         lead(status) OVER (PARTITION BY thread_id ORDER BY ordinal) AS next_status
  FROM orchestration_v2_projection_runs
)
SELECT provider, reason, next_status, count(*)
FROM runs LEFT JOIN errors ON errors.run_id = runs.run_id AND rank = 1
WHERE status = 'failed'
GROUP BY provider, reason, next_status
```
