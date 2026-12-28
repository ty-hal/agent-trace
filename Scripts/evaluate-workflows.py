#!/usr/bin/env python3
"""Aggregate local audit JSONL. No message text, project names or identifiers in output."""
import argparse
import json
import math
from collections import Counter, defaultdict
from statistics import median


def distribution(values):
    values = sorted(x for x in values if type(x) in (int, float) and math.isfinite(x) and x >= 0)
    return {"samples": len(values), "median": median(values) if values else None,
            "p90": values[math.ceil(.9 * len(values)) - 1] if values else None}


def evaluate(rows):
    observed, checks, variants = {}, defaultdict(list), defaultdict(dict)
    counts = Counter()
    for event in rows:
        key = tuple(event.get(k) for k in ("environment_id", "thread_id", "run_id"))
        if not all(isinstance(x, str) and x for x in key):
            counts["unattributed"] += 1
            continue
        if event.get("event") == "check":
            checks[key].append(event)
        elif key in observed:
            counts["duplicate_records"] += 1
        else:
            observed[key] = event
    passed, durations, waits, recovery, retries = [], [], [], [], []
    for key, row in observed.items():
        counts["runs"] += 1
        if row.get("outcome") == "completed":
            counts["completed"] += 1
        evidence = [c for c in checks[key] if c.get("command") and c.get("ts")
                    and c.get("commit") and c["commit"] == row.get("commit")
                    and type(c.get("exit_status")) is int]
        successes = [c for c in evidence if c["exit_status"] == 0]
        if successes:
            counts["verified"] += 1
            times = [c.get("elapsed_s") for c in successes if type(c.get("elapsed_s")) in (int, float)
                     and c["elapsed_s"] >= 0]
            if times:
                passed.append(min(times))
            if row.get("source_run_id"):
                counts["verified_recoveries"] += 1
                recovery.append(row.get("recovery_s"))
        elif not evidence:
            counts["unverified"] += 1
        if row.get("outcome") == "completed" and any(c["exit_status"] for c in evidence):
            counts["completed_with_failed_check"] += 1
        durations.append(row.get("duration_s"))
        waits.append(row.get("queue_delay_s"))
        retries.append(row.get("retries"))
        if all(row.get(x) for x in ("case", "base", "variant")):
            pair = (row["case"], row["base"], row.get("trial", 0))
            variant = row["variant"]
            if variant in variants[pair]:
                raise ValueError("Repeated trial requires a distinct trial number")
            variants[pair][variant] = (bool(successes), row.get("duration_s"))
    pairs = [v for v in variants.values() if "baseline" in v and "candidate" in v]
    return dict(counts=dict(counts), duration_s=distribution(durations), first_passing_check_s=distribution(passed),
                queue_delay_s=distribution(waits), recovery_s=distribution(recovery), retries=distribution(retries),
                matched_trials=len(pairs), unmatched_trials=len(variants)-len(pairs),
                matched={v: dict(verified=sum(p[v][0] for p in pairs),
                                 duration_s=distribution(p[v][1] for p in pairs))
                         for v in ("baseline", "candidate")})


def self_test():
    rows = []
    for case in ("swift-bug", "failing-check", "ambiguous-login", "interrupted-branch", "dependency", "missing-tool"):
        for variant in ("baseline", "candidate"):
            row = dict(environment_id=variant, thread_id=case, run_id="r", case=case, base="fixture-v1",
                       variant=variant, duration_s=20 if variant == "baseline" else 10,
                       outcome="completed", commit="result")
            rows.append(row)
            rows.append(dict(row, event="check", command="fixture", ts="2026-01-01T00:00:00Z",
                             exit_status=int(case == "failing-check"), elapsed_s=8))
    rows += [dict(rows[0], run_id="unknown", case=None), rows[0], {}]
    result = evaluate(rows)
    assert result["matched_trials"] == 6
    assert result["counts"] == dict(runs=13, completed=13, verified=10, unverified=1,
                                    completed_with_failed_check=2, duplicate_records=1, unattributed=1)
    assert result["first_passing_check_s"] == dict(samples=10, median=8, p90=8)
    assert result["matched"]["candidate"]["duration_s"]["median"] == 10
    assert evaluate([rows[0], dict(rows[1], commit="wrong")])["counts"]["unverified"] == 1
    print("Evaluation fixtures passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("logs", nargs="*", type=argparse.FileType("r"))
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
    if args.logs:
        print(json.dumps(evaluate(json.loads(line) for stream in args.logs for line in stream if line.strip()), indent=2))
    elif not args.self_test:
        parser.error("Provide audit JSONL or --self-test")
