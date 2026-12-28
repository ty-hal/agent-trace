"""Measure projected T3 command lifetimes in one archived snapshot."""
import argparse
from datetime import datetime, timezone
import re
from collections import Counter, defaultdict
from contextlib import closing
import hashlib
import json
import math
from pathlib import Path
import sqlite3
from statistics import median
import tempfile
import zlib


def restore(archive, source, cutoff, dest):
    with closing(sqlite3.connect(archive.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        db.execute("BEGIN")
        row = db.execute("""
            SELECT stamp, ids FROM versions WHERE path=? AND stamp<=?
            ORDER BY stamp DESC LIMIT 1
        """, (source, cutoff)).fetchone()
        if not row:
            raise ValueError("No matching snapshot")
        stamp, ids = row
        if not ids or len(ids) % 32:
            raise ValueError("Invalid block list")
        with dest.open("xb") as out:
            for offset in range(0, len(ids), 32):
                key = ids[offset:offset + 32]
                block = db.execute("SELECT data FROM blocks WHERE id=?", (key,)).fetchone()
                if not block:
                    raise ValueError("Missing block")
                data = zlib.decompress(block[0])
                if hashlib.sha256(data).digest() != key:
                    raise ValueError("Damaged block")
                out.write(data)
    return stamp


def merged_ms(intervals):
    end = None
    total = 0
    for start, stop in sorted(intervals):
        total += max(0, stop - max(start, end if end is not None else start))
        end = max(stop, end) if end is not None else stop
    return total


# SQLite julianday() is measured from noon in 4714 BC.
UNIX_EPOCH_MS = 2440587.5 * 86400000
TARGET = re.compile(
    r"\btarget\s*=\s*(?:datetime\.)?datetime\("
    r"([0-9, ]{9,48}),\s*tzinfo\s*=\s*(?:datetime\.)?timezone\.utc\)"
)


def scheduled_target(command):
    """Conservatively recognize a single UTC deadline without running trace code."""
    matches = TARGET.findall(command)
    if (len(matches) != 1 or not re.search(r"\btime\.sleep\(delay\)", command)
            or not re.search(r"\btarget\s*-\s*(?:datetime\.)?datetime\.now", command)):
        return None
    try:
        parts = [int(x) for x in matches[0].split(",")]
        if 5 <= len(parts) <= 6:
            return UNIX_EPOCH_MS + datetime(*parts, tzinfo=timezone.utc).timestamp() * 1000
    except (ValueError, OverflowError):
        pass
    return None


def schedule_stats(records):
    counts = Counter()
    targets = set()
    commands = set()
    windows = []
    for start, stop, command in records:
        if not all(token in command for token in ("time.sleep", "total_seconds", "delay", "target")):
            continue
        counts["scheduled_sleep_candidates"] += 1
        counts["candidate_ms"] += stop - start
        counts["watchlist_candidates"] += "--watchlist" in command
        commands.add(command)
        windows.append((start, stop))
        target = scheduled_target(command)
        if target is None or target <= start:
            continue
        targets.add(target)
        counts["literal_deadlines"] += 1
        counts["ended_before_deadline"] += stop < target
        counts["before_deadline_ms"] += min(stop, target) - start
        counts["after_deadline_ms"] += max(0, stop - target)
    if windows:
        counts["distinct_candidate_inputs"] = len(commands)
        counts["distinct_deadlines"] = len(targets)
        counts["candidate_union_ms"] = merged_ms(windows)
    return counts


def summarize(rows):
    durations = []
    intervals = defaultdict(list)
    status_counts = Counter()
    by_run = defaultdict(Counter)
    candidates = defaultdict(list)
    invalid = missing_end = after = unknown = post = clipped = pre = 0
    for run, status, start, stop, requested, completed, *details in rows:
        if start is None or stop is None or stop < start:
            invalid += 1
            continue
        duration = stop - start
        durations.append(duration)
        if duration < 600_000:
            continue
        status_counts[status if status in ("completed", "failed", "cancelled",
                                          "interrupted") else "other"] += 1
        if run is not None:
            counts = by_run[run]
            counts["calls"] += 1
            counts["duration_ms"] += duration
            counts["after_run"] += completed is not None and stop > completed
            if details:
                code, command = details
                counts["exit_130_or_143"] += code in (130, 143)
                if isinstance(command, str):
                    candidates[run].append((start, stop, command))
        missing_end += completed is None
        after += completed is not None and stop > completed
        if run is None or requested is None or completed is None or completed < requested:
            unknown += duration
            continue
        post += max(0, stop - max(start, completed))
        pre += max(0, min(stop, requested) - start)
        left, right = max(start, requested), min(stop, completed)
        if left < right:
            intervals[run].append((left, right))
            clipped += right - left

    durations.sort()
    n = len(durations)
    largest = {}
    if by_run:
        key = max(by_run, key=lambda run: by_run[run]["duration_ms"])
        largest = by_run[key]
        largest.update(schedule_stats(candidates[key]))
    return dict(largest_linked_tail_run=dict(largest), timed=n, invalid_or_missing=invalid,
                median_s=median(durations) / 1000 if n else None,
                p95_s=durations[math.ceil(.95 * n) - 1] / 1000 if n else None,
                total_s=sum(durations) / 1000,
                long_commands=dict(count=sum(status_counts.values()), statuses=dict(status_counts),
                                   missing_run_end=missing_end, ending_after_run=after,
                                   unknown_window_s=unknown / 1000, before_run_s=pre / 1000,
                                   after_run_s=post / 1000, in_run_s=clipped / 1000,
                                   runs_with_overlap=len(intervals),
                                   union_per_run_s=sum(map(merged_ms, intervals.values())) / 1000))


def report(archive, source, cutoff):
    with tempfile.TemporaryDirectory() as folder:
        dest = Path(folder) / "snapshot"
        stamp = restore(archive, source, cutoff, dest)
        with closing(sqlite3.connect(dest.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
            # Round each endpoint to milliseconds before computing durations.
            rows = db.execute("""
                SELECT i.run_id, i.status,
                  round(julianday(json_extract(i.payload_json,'$.startedAt'))*86400000),
                  round(julianday(json_extract(i.payload_json,'$.completedAt'))*86400000),
                  round(julianday(r.requested_at)*86400000),
                  round(julianday(r.completed_at)*86400000),
                  json_extract(i.payload_json,'$.exitCode'),
                  CASE WHEN instr(i.payload_json, 'time.sleep') > 0
                       THEN json_extract(i.payload_json,'$.input') END
                FROM orchestration_v2_projection_turn_items i
                LEFT JOIN orchestration_v2_projection_runs r ON r.run_id=i.run_id
                WHERE i.type='command_execution'
            """)
            return dict(stamp=stamp, **summarize(rows))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path,
                        default=Path.home() / ".local/share/agent-history/archive.sqlite")
    parser.add_argument("--as-of", type=int, default=2**63 - 1)
    parser.add_argument("--secondary", action="store_true")
    args = parser.parse_args()
    prefix = ".t3-secondary" if args.secondary else ".t3"
    print(json.dumps(report(args.archive, prefix + "/userdata/statev2.sqlite", args.as_of),
                     sort_keys=True, indent=2))
