#!/usr/bin/env python3
"""Exercise database rollback and restart behavior in a fresh private directory."""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
from tempfile import TemporaryDirectory


def run(executable, root):
    db = root / "queue.sqlite"

    def cli(command, *args, data=None, success=True):
        proc = subprocess.run([executable, "--schedule", command, *args, "--storage", db, "--json"],
                              input=json.dumps(data), text=True, capture_output=True, timeout=30)
        assert (proc.returncode == 0) == success, proc.stderr
        return json.loads(proc.stdout) if success else proc.stderr

    batch = [dict(providerID="fixture", targetType="t3Thread", threadID="t", prompt="private fixture",
                  triggerType="atTime", at="2099-01-01T00:00:00Z", isPaused=True)]
    preview = cli("batch", "--dry-run", "--file", "-", data=batch)
    assert not db.exists() and "private fixture" not in str(preview)
    saved = cli("batch", "--file", "-", data=batch)
    # A separate writer exits without SQLite close or commit. The last committed
    # queue must still be readable through the production CLI.
    child = subprocess.run([sys.executable, "-c", """
import os, sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
conn.execute('BEGIN IMMEDIATE')
conn.execute('DELETE FROM schedules')
os._exit(23)
""", db])
    assert child.returncode == 23 and cli("list") == saved
    with sqlite3.connect(db) as conn:
        conn.execute("""CREATE TRIGGER simulated_full BEFORE INSERT ON schedules
                        BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END""")
    error = cli("batch", "--file", "-", data=batch, success=False)
    assert "disk is full" in error and cli("list") == saved
    with sqlite3.connect(db) as conn:
        conn.execute("DROP TRIGGER simulated_full")
        row = saved[0]
        row.update(status={"running": {}}, isPaused=False,
                   claim=dict(environmentID="env", target=row["target"], startedAt="2026-01-01T00:00:00Z"))
        conn.execute("UPDATE schedules SET payload=?", (json.dumps(row).encode(),))
    assert cli("outcomes")[0]["state"] == "uncertain"
    assert cli("outcomes")[0]["missingReceipt"]
    with sqlite3.connect(db) as conn:
        row.pop("claim")
        row.update(status={"sent": {}}, sentCount=1, attempts=[dict(environmentID="env", threadID="t",
                   runID="r", acceptedAt="2026-01-01T00:00:00Z", outcome="completed")])
        conn.execute("UPDATE schedules SET payload=?", (json.dumps(row).encode(),))
    args = [row["id"], "--run", "r", "--command", "make test", "--commit", "a"*40,
            "--exit", "1", "--at", "2026-01-01T00:01:00Z"]
    result = cli("record-check", *args)
    assert result["state"] == "completed" and result["lastCheck"]["exitStatus"] == 1
    assert "private fixture" not in str(result)
    assert cli("outcomes") == [result]
    print("Abrupt transaction exit, simulated full disk, uncertain claim and persisted failed check passed")


if __name__ == "__main__":
    with TemporaryDirectory(prefix="at-faults-") as directory:
        run(Path(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/AgentTrace").resolve(), Path(directory))
