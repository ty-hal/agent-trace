# Evaluating agent workflows

Enable **Record session audit log** in Settings. Use **Reveal Log** to locate
the JSONL file. Analysis runs locally with Python 3 and requires no packages.

```sh
python3 Scripts/evaluate-workflows.py --self-test
python3 Scripts/evaluate-workflows.py /path/to/session-audit.jsonl
```

Schema 2 records observed terminal transitions, keyed by environment, thread
and run. Missing identifiers are counted separately. A missing metric is
unknown. Duration includes time waiting for input. The logger observes sessions
while the app is running and cannot measure all provider activity.

For a controlled trial, export a copy of the relevant rows. Add the fields
`case`, `base` (the frozen starting commit), `trial`, `variant` (baseline or
candidate), and `commit` (the resulting commit). Run the same check on the
result of each trial and append an evidence row like the following.

```json
{"event":"check","environment_id":"fixture","thread_id":"thread","run_id":"run","command":"make test","exit_status":0,"commit":"result","ts":"2026-12-27T10:00:00Z","elapsed_s":42}
```

Use the same identifiers as the audit row. Only successful checks with a
matching commit count as verified. Use elapsed seconds from the task start,
including any failed attempts. A check's command should name the predetermined
grader and omit arguments containing credentials. The evaluator trusts the
supplied evidence. It does not execute commands from logs or infer verification
from a completed turn.

Optional numeric fields on trial rows include `queue_delay_s`, `retries` and
`recovery_s`. Include `source_run_id` for a recovery. The evaluator reports
sample sizes alongside median and nearest-rank p90. Compare matching trials
only, vary one factor at a time and review failures before interpreting speed.
The built-in synthetic fixtures test aggregation and missing evidence. They
provide no evidence of a model speedup or real-world coding accuracy.

## Schedule evidence

`AgentTrace --schedule outcomes --json` reports delivery state, observed run
outcome, destination link, missing receipts and the last recorded check without
printing scheduled prompts. Add `--here` to scope results to this chat.

A local check harness can attach its result with the following command.
Supply the exact run ID and the full commit that was tested. Record a safe
command label without arguments containing credentials.

```sh
AgentTrace --schedule record-check "$schedule" --run "$run" --command "make test" \
  --commit "$tested_commit" --exit "$exit_code" --at "$finished_at" --json
```

This is caller-supplied evidence. Recording a result never executes the command.
The most recent result can fail even after the T3 run completed successfully.
For a reviewed recovery, elapsed time starts at the source run's terminal
timestamp and ends at the first recorded passing check. Missing timestamps
remain unknown. The report uses wall time and includes human review.
