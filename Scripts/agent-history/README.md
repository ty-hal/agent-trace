# Agent history archive

From a logged-in macOS account, run `python3 Scripts/agent-history/install.py` from the repository root. It copies the archive script into `~/.local/share/agent-history` and registers a user LaunchAgent for 03:15 local time daily. Reinstalling updates the script and preserves the archive database. The installer sets up the archive only. For native retention, set Claude Code's `cleanupPeriodDays` to 190, set `history.persistence = "save-all"` without a size cap in both Codex configurations, and set Gemini CLI's `general.sessionRetention.enabled` to false.

To capture immediately, run `launchctl kickstart "gui/$(id -u)/local.tyhal.agent-history"`. Check `daily.log` for a completion line and `errors.log` for failures in the archive directory.

## What the archive saves

| Agent | Local data captured |
| --- | --- |
| Claude Code | Project transcript JSONL files and the prompt history JSONL if present |
| Codex | Prompt history, active and archived session JSONL files, and the session index from both profiles |
| Gemini CLI | Chat JSON files under the local project cache |
| Antigravity | Conversation and conversation-summary SQLite databases from standalone CLI and T3 provider stores |
| T3 Code | The main state database for each local T3 profile, including thread history and other state stored in that database |
| Cursor | Project transcripts and selected chat records from its global database |
| OpenCode | The local OpenCode SQLite database |
| Copilot | CLI session event logs and local editor chat session files in matching workspace storage |

Depending on the app, conversation data can contain prompts, replies, tool calls and output, code excerpts, timestamps, and project paths. The script copies whole databases where listed, except for Cursor's filtered export. Remote-only chats, separate attachments and caches, and Grok are outside the capture scope. A daily snapshot can miss conversations removed before it runs.

The archive stores compressed, deduplicated file blocks and records each version's original relative path and capture time. Versions expire 190 days after their last capture. SQLite reuses freed pages, so the archive file can retain its peak size.

## Recovery

This repository stores the script and installer. The history itself lives in `~/.local/share/agent-history/archive.sqlite`. To recover after disk loss, keep a separate private backup of that database. Use SQLite's online backup command for a consistent copy, including while the LaunchAgent is active.

```sh
cd ~/.local/share/agent-history
sqlite3 archive.sqlite ".backup '/path/to/private-backup/agent-history.sqlite'"
sqlite3 -readonly archive.sqlite "SELECT path, datetime(stamp,'unixepoch','localtime') FROM versions ORDER BY stamp DESC"
```

On a replacement Mac, place the recovered database at the archive path before the first capture and run the installer. To extract a single archived file, run the command below with a new output path. Append an optional Unix timestamp to select the latest version at or before that time.

```sh
/usr/bin/python3 ~/.local/share/agent-history/history.py .codex/history.jsonl ~/recovered-history.jsonl
```

Run extraction between captures. Restored files are available for inspection or app-specific recovery. Keep the database out of Git because it contains private conversation data.

## Measure long command lifetimes

From the repository root, run the report directly with Python 3.9 or later.
It needs temporary disk space for one decompressed T3 state database.
It reads the archive in a single transaction and removes the private
temporary copy on normal exit. Avoid interrupting with SIGKILL.

```sh
python3 -B Scripts/agent-history/command_time.py
python3 -B Scripts/agent-history/command_time.py --secondary
/usr/bin/time -l python3 -B Scripts/agent-history/command_time.py --as-of 1798426282
python3 -B -m unittest discover -s Scripts/agent-history
```

Use --archive PATH for another local archive. The stamp selects the latest
version captured at or before that Unix second. Each report reads only one
projection, one row per turn item. Never sum successive snapshots or add
provider logs to T3 totals. The snapshot contains cumulative history.
For a before/after comparison use isolated T3 profiles with the same workload
and number of runs, archive each separately and compare union_per_run_s
divided by the number of workload runs, including runs without long commands.
Check error counts, missing coverage and all-command p95 alongside it.
A command falling just below 600 seconds drops out of the tail entirely.

The top level covers commands with ordered start and completion timestamps.
The long_commands section covers intervals of at least 600 seconds.
in_run_s sums each interval clipped to request through run completion.
union_per_run_s merges overlap within each run, then sums across runs.
Parallel runs can still overlap. unknown_window_s includes unmatched runs
and incomplete or reversed windows. The report measures recorded lifetimes,
which can include background work and reporting delays. To measure actual
blocking, instrument the caller's await intervals and process exit in T3.

## Live command lifecycle probe

In a macOS Codex session hosted by T3, set the database in lifecycle.js
to the instance owning the current thread and run its contents in a
functions.exec cell from the repository root. This uses the harness API,
not Node. It requires CODEX_HOME, CODEX_THREAD_ID and T3CODE_THREAD_ID.
The probe reads only the last 8 MiB of the active rollout and up to 100
recent projected commands in this thread. Missing or duplicate markers
fail correlation. Run again if a projection has not arrived yet.

Each pair touches 1 and 32 MiB in separate Python children and sleeps
500 ms. RSS comes from macOS wait4 for each child. All offsets in ms
start at parent observation of child exit. Provider time comes from
Codex item_completed, completed and updated from T3 projected fields,
and resumed from JavaScript immediately after awaiting exec_command.
These wall clocks include wrapper teardown and scheduling. They do not
measure SQLite commit time, model resume or T3 server memory.

## Yielded commands and cleanup

Use cleanup_probe.js in the same Codex cell environment as lifecycle.js.
Each of three rounds yields four concurrent commands. Two exit naturally
after 600 ms, one of which waits 1.4 seconds after yield before collecting
the result. The other two send SIGTERM to their own child after 600 ms,
with either default termination or a 500 ms cleanup handler. The parent
checks exit status and reaps its child. This exercises child termination
and result collection, without cancelling a T3 turn. The first output
records time from dispatch and wait4 latency (including cleanup), followed
by per-trial offsets from observed exit. A yielded command is still running.

In command_time.py, largest_linked_tail_run selects the non-null run ID
with the greatest summed duration among commands lasting at least 600 s.
The report flags scheduled sleep candidates by the presence of time.sleep,
total_seconds, delay and target in command text. It counts --watchlist
separately. That argument alone provides no evidence of a T3 subscription.
Candidate duration is summed across commands. The union counts overlapping
intervals once, including time outside run boundaries.

For a narrower subset the report recognizes a single literal future UTC
target assignment, subtraction of datetime.now and time.sleep(delay).
Before/after milliseconds partition these recorded lifetimes around the
deadline. They do not measure CPU, actual sleep or avoidable work.
Distinct inputs use exact text equality in memory. Two jobs with the same
deadline may perform different work. Comments, embedded scripts and dynamic
schedules can cause false positives or omissions. No command is executed.
Exit codes 130 and 143 are consistent with interruption or termination,
but cannot establish who initiated it.
