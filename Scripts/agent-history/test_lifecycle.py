import contextlib
import io
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

from lifecycle import compare


class LifecycleTests(unittest.TestCase):
    def test_event_correlation(self):
        with tempfile.TemporaryDirectory() as folder, contextlib.closing(sqlite3.connect(":memory:")) as db:
            log = Path(folder) / "events"
            item = dict(type="CommandExecution", command=["sh", "-c", "private marker"])
            event = dict(type="item_completed", item=item, completed_at_ms=1010)
            log.write_text(json.dumps(dict(payload=event)) + "\n")
            db.execute("""CREATE TABLE orchestration_v2_projection_turn_items
                          (thread_id, type, ordinal, updated_at, payload_json)""")
            end = "1970-01-01T00:00:01.012Z"
            db.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES ('a','command_execution',1,?,?)",
                       (end, json.dumps(dict(input="private marker", completedAt=end))))
            args = db, log, "a", {"marker": [1000, 1048576, 1013]}
            with contextlib.redirect_stdout(io.StringIO()) as output:
                compare(*args)
            self.assertEqual(json.loads(output.getvalue()), dict(rss_mib=1, provider_ms=10,
                             completed_ms=12, updated_ms=12, resumed_ms=13))
            log.write_text(log.read_text() * 2)
            with self.assertRaises(ValueError):
                compare(*args)
