#!/usr/bin/env python3
"""Exercise the real CLI with a disposable queue, no server or credentials."""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Barrier
from uuid import uuid4


def check(executable, storage):
    def invoke(command, *args, data=None):
        return subprocess.run(
            [executable, "--schedule", command, *args, "--storage", storage, "--json"],
            input=json.dumps(data), text=True, capture_output=True, timeout=30,
        )

    def submit(item):
        return invoke("batch", "--file", "-", data=[item])

    def rows():
        result = invoke("list")
        result.check_returncode()
        return json.loads(result.stdout)

    items = [dict(requestID=str(uuid4()), prompt=f"fixture {i}", providerID="fixture",
                  targetType="t3Thread", threadID="isolated", triggerType="atTime",
                  at="2099-01-01T00:00:00Z", isPaused=True) for i in range(16)]
    start = Barrier(len(items))

    def concurrent_submit(item):
        start.wait(timeout=15)
        return submit(item)

    with ThreadPoolExecutor(max_workers=len(items)) as workers:
        results = list(workers.map(concurrent_submit, items))
    accepted = {item["requestID"] for item, result in zip(items, results) if result.returncode == 0}
    persisted = [row["id"].lower() for row in rows()]
    print(f"acknowledged={len(accepted)} persisted={len(persisted)} lost={len(accepted - set(persisted))}")
    if not accepted or set(persisted) != accepted or len(persisted) != len(accepted):
        raise SystemExit("Concurrent writes did not match acknowledged requests")
    for item in items:
        submit(item).check_returncode()
    saved = rows()
    if len(saved) != len(items) or {row["id"].lower() for row in saved} != {i["requestID"] for i in items}:
        raise SystemExit("Retry did not converge to exactly one row per request")
    changed = dict(items[0], at="2099-01-02T00:00:00Z")
    if submit(changed).returncode == 0 or rows() != saved:
        raise SystemExit("Conflicting request replay was accepted or changed the queue")
    print("All IDs recovered exactly once. Changed trigger rejected.")


if __name__ == "__main__":
    with TemporaryDirectory(prefix="agent-trace-concurrency-") as directory:
        for suffix in ("json", "sqlite"):
            check(Path(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/AgentTrace").resolve(),
                  Path(directory) / ("queue." + suffix))
