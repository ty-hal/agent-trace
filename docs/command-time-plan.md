# Execution prompt for measuring long T3 commands

Work in Agent Trace, following AGENTS.md. Determine how much of the long
command tail overlaps the associated run. The primary T3 snapshot at Unix
1798426282 contains 24,689 command items. An independent SQLite survey
found 84 lasting at least 600 seconds, 57 with a matched run end and 20
finishing after it. Long intervals can include intentional waits, parallel
work and delayed completion reporting. No reliable process telemetry or
blocking signal was found. Do not change process lifetimes on this evidence.

1. Add a standalone Python standard-library report under Scripts/agent-history.
   Open the archive read-only, restore one latest statev2 snapshot at or
   before a cutoff using history.py's verified block format and private
   temporary storage. Avoid importing its executable capture loop.
2. Join projected command items to runs. Report missing timing, count,
   median, nearest-rank p95, summed seconds and status breakdown for the
   long tail. Clip to request through completion and merge intervals per
   run. Separate unlinked time and post-run time. Never emit trace content.
3. Test overlap, incomplete timing, corruption, version selection and privacy
   with synthetic fixtures. Document how to repeat on a second cohort.
4. From the repository root run
   `python3 -B -m unittest discover -s Scripts/agent-history`,
   `make test` and three repetitions of
   `/usr/bin/time -l python3 -B Scripts/agent-history/command_time.py --as-of 1798426282`.
   Finish when tests pass, the counts above reconcile, merged time never
   exceeds summed clipped time, and three identical reports have measured
   elapsed time and peak RSS. Record any unavailable baseline after retention.

## Execution record

The pinned report reproduced all four baseline counts. The 84 long items
totalled 206.47 hours. Of these, 7.46 hours lacked run ends, 22.02 hours
followed completion and 176.98 hours fell inside run windows. A separate
endpoint sweep confirmed 99,204,690 ms of coverage across 24 runs after
merging. One run contained 26 distinct long inputs totalling 174.44 hours.
Investigate concurrent waits and delayed terminal updates there first.
Compare actual process exit, provider completion, T3 item completion and
caller resume on a controlled parallel workload before changing cancellation.

Three macOS runs took 1.79, 1.49 and 1.44 seconds. Peak scanner RSS was
39,534,592, 40,910,848 and 39,354,368 bytes. All reports matched byte for
byte. The default-account Swift fixture required `env -u CODEX_HOME make test`
in a secondary Codex shell.

## Follow-up diagnosis and corrected interpretation

The original watch substring matched a watchlist argument. None of those
21 commands referenced a T3 thread or invoked t3-watch. The expanded
classifier found 22 distinct scheduled-sleep candidate inputs in the
26-command run. Their summed 170.63 hours cover 22.67 hours after merging
overlap without run clipping. Thirteen had recognizable future UTC targets
with 12 distinct deadlines. Seven ended early. Across all 13, 319,535.078
seconds preceded their deadlines and 156.817 seconds followed them.
Shared deadlines do not establish equivalent work. Avoid changing thread
notifications or cancelling jobs based on these signals.

In three controlled trials per condition, delaying collection moved median
caller resume from 16 to 1,013 ms while the T3 completion timestamp stayed
within 17 ms of child exit in delayed trials. This tests yielded processes,
not cancellation of a whole T3 run. The historical archive cannot establish
actual CPU usage or sleep duration.

The expanded report reproduced byte-for-byte in 3.84, 2.75 and 2.81 seconds
with 39.2, 38.7 and 39.2 MiB peak scanner RSS. Six Python and 90 Swift
tests passed. Use these figures for the expanded report going forward.
