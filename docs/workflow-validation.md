# Agent Trace workflow validation

Local macOS validation against the [workflow review](agent-workflow-review.md) baseline at `5373ee7`. The tests use disposable schedules and fake runners. The read-only route check is the only step below that needs the local T3 environments.

| Area | Evidence | Boundary |
|---|---|---|
| Account selection | RouteIsolationTests exercises a secondary alias and login replacement during rotation. The bundled doctor found both local runtimes and matched this thread and checkout on secondary only. | A runtime probe cannot guarantee a future send will succeed. |
| Delivery | ReceiptTests changes question state during preparation and follows the original run across restart. DispatchClaimTests rejects unrelated, missing and old receipts. RunEvidenceTests distinguishes outcome from check evidence. | A request can still arrive between preflight and send. An uncertain claim needs reconciliation. |
| Persistence | QueueTransactionTests races two CLI writers with an app-store edit and rejects stale writes and corrupt input. The process harness replays IDs and rejects different triggers. The fault harness interrupts a transaction and injects a SQLite abort. | The disk error is simulated. Separate crash probes terminate inside the fake runner before and after writing a simulated acceptance marker. |
| Quota | QuotaPolicyTests advances a clock through one blocked hour. A 30-second fallback produces 120 evaluations versus 3,600 at one second. Tests cover stale observations, model limits, overlapping resets and a strict buffer. | This measures timer decisions, not battery consumption. |
| Recovery | RecoveryTests mutates dirty and untracked files and exercises a resumed source and competing writer. The reviewed handoff carries checkout and source identity. | The reviewer supplies task context and check details. No live handoff or recovery latency measurement was performed. |
| Access | RouteAccessTests uses two homes, shared and broken links, quoted server names, nested settings, missing backups and edits before undo. Trust revocation preserves unrelated keys and nested tables. | The comparison reports local configuration. Runtime-only grants and environment availability remain unknown. Complex TOML can require manual editing. |
| Attribution | SessionStoreTests exercises repeated runs and overlapping thread IDs. Session audit and context tests cover missing observations and cache expiry. The evaluator checks synthetic matched trials. | Check records are supplied evidence. There is no measured change in real task success or token cost yet. |

## Reproduce

Run from the repository root with the supported Swift toolchain. The restart probe requires the debug test binary from the preceding build.

```sh
env -u CODEX_HOME -u T3CODE_HOME make test
CODEX_HOME="$HOME/.codex_secondary" T3CODE_HOME="$HOME/.t3-secondary" make test
python3 Scripts/check-dispatch-restart.py
make capture
app="build/Agent Trace.app"
codesign --verify --deep --strict --verbose=2 "$app"
binary="$app/Contents/MacOS/AgentTrace"
python3 Scripts/check-queue-concurrency.py "$binary"
python3 Scripts/check-queue-faults.py "$binary"
python3 Scripts/evaluate-workflows.py --self-test
"$binary" --schedule doctor --here --json
```

Inspect the settings, usage, access and scheduling images in `artifacts/latest/`. Capture exercises AppKit offscreen. It does not exercise launch at login, system permission dialogs or a real provider login. The release bundle is ad-hoc signed. Existing JSON queues require the explicit [migration procedure](../README.md#queue-storage-and-migration). Keep previous builds closed after switching.

For production outcome measurement, use the [matched trial protocol](workflow-evaluation.md) and report missing receipts and incomplete pairs alongside successful checks.

## Local results

Both home configurations passed 118 tests in 25 suites. Both crash stages produced zero repeat sends after restart. Each backend acknowledged and persisted 16 of 16 concurrent submissions, with one row per ID after replay. Changing a trigger under an existing ID failed without changing the queue. Fault injection, evaluator fixtures, release capture and strict signature verification passed locally. Hosted CI was not run.
