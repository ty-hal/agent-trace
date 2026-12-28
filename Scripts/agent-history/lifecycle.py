"""Controlled macOS Codex/T3 probe. See README for the harness invocation."""
import datetime
import json
import os
from pathlib import Path
import sqlite3
import sys
import time


def worker(mib):
    if sys.platform != "darwin" or mib not in (1, 32):
        raise ValueError("Expected a macOS 1 or 32 MiB probe")
    pid = os.fork()
    if pid == 0:
        data = bytearray(mib * 1024 * 1024)
        for i in range(0, len(data), 4096):
            data[i] = 1
        time.sleep(.5)
        os._exit(0)
    _, status, usage = os.wait4(pid, 0)
    observed = time.time_ns() // 1000000
    if status:
        raise RuntimeError("Worker failed")
    print(json.dumps([observed, usage.ru_maxrss]))


def compare(db, rollout, thread, samples):
    # Match only unique synthetic markers, never print source text.
    provider = {}
    with rollout.open("rb") as stream:
        stream.seek(max(0, rollout.stat().st_size - 8 * 1024 * 1024))
        if stream.tell():
            stream.readline()
        for line in stream:
            if b'CommandExecution' not in line:
                continue
            try:
                p = json.loads(line)["payload"]
            except json.JSONDecodeError:
                continue
            item = p.get("item") or {}
            if p.get("type") == "item_completed" and item.get("type") == "CommandExecution":
                for marker in samples:
                    if marker in str(item["command"]):
                        provider.setdefault(marker, []).append(p["completed_at_ms"])
    rows = db.execute("""
        SELECT json_extract(payload_json,'$.input'), json_extract(payload_json,'$.completedAt'),
               updated_at FROM orchestration_v2_projection_turn_items
        WHERE thread_id=? AND type='command_execution' ORDER BY ordinal DESC LIMIT 100
    """, (thread,)).fetchall()
    for marker, (exit_ms, rss, resumed) in samples.items():
        matches = [(end, updated) for cmd, end, updated in rows if marker in (cmd or "")]
        if len(matches) != 1 or len(provider.get(marker, [])) != 1:
            raise ValueError("Missing or ambiguous probe marker")
        end, updated = matches[0]
        def offset(value):
            return round(datetime.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()*1000) - exit_ms
        print(json.dumps(dict(rss_mib=round(rss/1048576, 2),
                              provider_ms=provider[marker][0]-exit_ms,
                              completed_ms=offset(end), updated_ms=offset(updated),
                              resumed_ms=resumed-exit_ms)))


if __name__ == "__main__":
    if sys.argv[1] == "worker":
        worker(int(sys.argv[2]))
    else:
        base = Path(os.environ["CODEX_HOME"]) / "sessions"
        rollout, = base.glob("*/*/*/*" + os.environ["CODEX_THREAD_ID"] + ".jsonl")
        path = Path(sys.argv[1]).expanduser().resolve()
        db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)
        try:
            compare(db, rollout, os.environ["T3CODE_THREAD_ID"], json.load(sys.stdin))
        finally:
            db.close()
