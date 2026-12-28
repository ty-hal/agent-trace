import hashlib
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
import zlib

from command_time import report, summarize


class CommandTimeTests(unittest.TestCase):
    def test_nested_parallel_and_distinct_runs(self):
        rows = [
            ("a", "completed", 0, 1500000, 100000, 1300000),
            ("a", "completed", 200000, 800000, 100000, 1300000),
            ("b", "failed", 0, 600000, 0, 600000),
            (None, "private", 0, 600000, None, None),
            ("a", "failed", 1, None, None, None),
            ("a", "failed", 1, 0, None, None),
        ]
        result = summarize(rows)
        self.assertEqual(result["invalid_or_missing"], 2)
        self.assertEqual(result["median_s"], 600)
        self.assertEqual(result["p95_s"], 1500)
        tail = result["long_commands"]
        self.assertEqual(tail["in_run_s"], 2400)
        self.assertEqual(tail["union_per_run_s"], 1800)
        self.assertEqual(tail["after_run_s"], 200)
        self.assertEqual(tail["before_run_s"], 100)
        self.assertEqual(tail["unknown_window_s"], 600)
        self.assertNotIn("private", json.dumps(result))

    def test_snapshot_selection_and_integrity(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            db = sqlite3.connect(root / "source")
            db.executescript("""
                CREATE TABLE orchestration_v2_projection_runs(run_id, requested_at, completed_at);
                CREATE TABLE orchestration_v2_projection_turn_items(run_id, status, type, payload_json);
                INSERT INTO orchestration_v2_projection_turn_items VALUES
                ('secret','completed','command_execution',
                '{"input":"secret","startedAt":"2026-01-01T00:00:00Z","completedAt":"2026-01-01T00:00:01Z"}');
            """)
            db.close()
            data = (root / "source").read_bytes()
            archive = root / "archive"
            db = sqlite3.connect(archive)
            db.executescript("CREATE TABLE versions(path,stamp,ids); CREATE TABLE blocks(id,data);")
            ids = b""
            for block in (data[:512], data[512:]):
                key = hashlib.sha256(block).digest()
                ids += key
                db.execute("INSERT INTO blocks VALUES(?,?)", (key, zlib.compress(block)))
            db.executemany("INSERT INTO versions VALUES('test',?,?)", [(1, ids), (2, ids)])
            db.commit()
            result = report(archive, "test", 2)
            self.assertEqual(result["stamp"], 2)
            self.assertEqual(result["timed"], 1)
            self.assertEqual(result["total_s"], 1)
            self.assertNotIn("secret", json.dumps(result))
            self.assertEqual(report(archive, "test", 1)["stamp"], 1)
            db.execute("UPDATE blocks SET data=?", (zlib.compress(b"wrong"),))
            db.commit()
            db.close()
            with self.assertRaisesRegex(ValueError, "Damaged"):
                report(archive, "test", 2)


class TailRunTests(unittest.TestCase):
    def test_largest_linked_run(self):
        rows = [("private", "failed", 0, 700000, 0, 650000, 143, "time.sleep(1) --watchlist"),
                ("small", "completed", 0, 600000, 0, 700000, 0, ""),
                (None, "failed", 0, 900000, None, None, 130, "")]
        self.assertEqual(summarize(rows)["largest_linked_tail_run"],
                         dict(calls=1, duration_ms=700000, after_run=1,
                              exit_130_or_143=1))


class ScheduleTests(unittest.TestCase):
    def test_overlapping_jobs_with_shared_deadline(self):
        from command_time import schedule_stats, UNIX_EPOCH_MS
        t = UNIX_EPOCH_MS
        script = ("target = datetime(1970, 1, 1, 0, 10, tzinfo=timezone.utc); "
                  "delay = (target - datetime.now(timezone.utc)).total_seconds(); "
                  "time.sleep(delay) # --watchlist ")
        rows = [(t, t + 610000, script + "private-a"),
                (t + 1000, t + 590000, script + "private-b")]
        result = schedule_stats(rows)
        self.assertEqual(result["distinct_candidate_inputs"], 2)
        self.assertEqual(result["distinct_deadlines"], 1)
        self.assertEqual(result["ended_before_deadline"], 1)
        self.assertEqual(result["before_deadline_ms"], 1189000)
        self.assertEqual(result["after_deadline_ms"], 10000)
        self.assertEqual(result["candidate_union_ms"], 610000)
        self.assertNotIn("private", json.dumps(result))

    def test_ambiguous_or_invalid_targets(self):
        from command_time import scheduled_target, schedule_stats
        bad = "target=datetime(2026,13,1,0,0,tzinfo=timezone.utc);"
        suffix = "delay=(target-datetime.now()).total_seconds();time.sleep(delay)"
        self.assertIsNone(scheduled_target(bad + suffix))
        self.assertIsNone(scheduled_target(bad.replace("13", "12") * 2 + suffix))
        self.assertFalse(schedule_stats([(0, 1, "time.sleep(1) --watchlist")]))
