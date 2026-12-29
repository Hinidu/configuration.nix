"""Monitor checks run outside the owning session and its database lock."""

import contextlib
import io
import json
import os
from pathlib import Path
import sqlite3
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import agent_schedule as schedule
from test_schedule import LocalServer, script


class MonitorTest(unittest.TestCase):
    def setUp(self):
        storage = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(storage)
        self.enterContext(patch.dict(
            os.environ, XDG_STATE_HOME=storage, CODEX_THREAD_ID="first",
            CODEX_HOME=storage,
        ))
        self.server = LocalServer()
        self.server.cwd = storage
        self.enterContext(patch(
            "agent_schedule.connect",
            side_effect=lambda name: contextlib.nullcontext(self.server),
        ))
        self.enterContext(patch("time.time", return_value=600))

    def cli(self, *arguments, success=True):
        result = subprocess.run(
            [sys.executable, "-B", script, *arguments],
            text=True, capture_output=True,
        )
        self.assertEqual(result.returncode == 0, success, result.stderr)
        return result.stdout

    def test_opt_in_for_new_and_existing_schedules(self):
        with contextlib.closing(sqlite3.connect(self.root / "old")) as db:
            db.execute("""
                CREATE TABLE tasks (id INTEGER PRIMARY KEY, thread TEXT,
                    due INTEGER, period INTEGER, title TEXT, prompt TEXT)
            """)
            db.execute("INSERT INTO tasks VALUES "
                       "(1, 'first', 600, 300, 'Check', 'Private')")
            db.commit()
        schedule.database().parent.mkdir()
        (self.root / "old").rename(schedule.database())
        self.assertNotIn("monitor", self.cli("list"))
        with patch.dict(os.environ, CODEX_THREAD_ID="other"):
            self.cli("monitor", "1", success=False)
        converted = self.cli("monitor", "1", "--state", "15 of 83")
        self.assertIn("#1", converted)
        self.assertIn("Check", converted)
        self.cli("monitor", "1", success=False)
        self.assertIn("monitor", self.cli("list"))
        self.assertEqual(schedule.pending()[0]["due"], 600)
        self.cli("add", "--in", "1m", "--monitor", "--title", "Once", "Test",
                 success=False)
        self.cli("add", "--every", "5m", "--monitor", "--title", "More", "Test")
        self.assertEqual(self.cli("list").count("monitor"), 2)
        self.assertNotIn("15 of 83", self.cli("list"))
        self.check({"state": "20 of 83", "report": "", "done": False})
        self.assertIn("15 of 83", self.input_text())
        self.assertIn("Private", self.input_text())

    def start_monitor(self):
        schedule.add("first", 600, 300, "Варка", "Long private prompt",
                     monitor=True)

    def input_text(self):
        return (self.root / "input").read_text()

    def check(self, result, now=600):
        # The executable must run in the original project, with its input on
        # stdin, and must keep stdout and stderr out of the report.
        command = self.root / "codex"
        command.write_text(f"""#!{sys.executable}
from pathlib import Path
import sys
assert Path.cwd() == Path({str(self.root)!r})
if not Path(".git").exists() and "--skip-git-repo-check" not in sys.argv:
    sys.exit("Not inside a trusted directory")
assert "--trust" not in sys.argv
assert "--ephemeral" in sys.argv and "--no-daemon" in sys.argv
assert "--output-schema" in sys.argv
assert "private" not in str(sys.argv)
Path("input").write_text(sys.stdin.read())
Path(sys.argv[sys.argv.index("--output-last-message") + 1]).write_text(
    {json.dumps(result)!r}
)
print("noisy stdout")
""")
        command.chmod(0o700)
        with patch.dict(os.environ, PATH=str(self.root)):
            with patch("time.time", return_value=now):
                schedule.run_monitor(1)

    def test_quiet_checks_remember_progress_and_never_resume_the_owner(self):
        self.start_monitor()
        self.server.status = {"type": "notLoaded"}
        self.check({"state": "15 of 83", "report": "", "done": False})
        self.assertFalse(self.server.messages)
        self.assertEqual(schedule.pending()[0]["due"], 900)
        self.check({"state": "18 of 83", "report": "", "done": False}, 910)
        self.assertIn("15 of 83", self.input_text())
        self.assertEqual(self.server.status["type"], "notLoaded")
        self.assertFalse(self.server.messages)

    def test_cli_failure_keeps_diagnostics_private(self):
        self.start_monitor()
        command = self.root / "codex"
        command.write_text(f"""#!{sys.executable}
import sys
print("x" * 9000, file=sys.stderr)
if "--json" not in sys.argv:
    print(sys.stdin.read(), file=sys.stderr)
print("private tool output")
sys.exit("Cannot load configuration")
""")
        command.chmod(0o700)
        with patch.dict(os.environ, PATH=str(self.root)):
            with contextlib.redirect_stderr(io.StringIO()) as journal:
                schedule.run_monitor(1)
        log = schedule.database().parent / "monitor-1.stderr"
        self.assertIn(str(log), journal.getvalue())
        self.assertEqual(stat.S_IMODE(log.stat().st_mode), 0o600)
        self.assertLessEqual(log.stat().st_size, 8192)
        self.assertIn("Cannot load configuration", log.read_text())
        self.assertNotIn("private", log.read_text())
        self.assertNotIn("Cannot load configuration", journal.getvalue())
        self.assertEqual(len(self.server.messages), 1)
        self.assertNotIn("Cannot load configuration", self.server.messages[0])
        self.assertEqual(schedule.pending()[0]["due"], 900)

    def test_only_reports_reach_the_owner_and_completion_stops_the_task(self):
        self.start_monitor()
        self.check({"state": "private state", "report": "20 ready",
                    "done": False})
        self.assertEqual(len(self.server.messages), 1)
        self.assertIn("20 ready", self.server.messages[0])
        self.assertNotIn("private", self.server.messages[0])
        self.assertNotIn("noisy", self.server.messages[0])
        self.check({"state": "final", "report": "80 ready", "done": True}, 900)
        self.assertEqual(len(self.server.messages), 2)
        self.assertEqual(schedule.pending(), [])

    def test_blocked_owner_retries_report_without_another_check(self):
        self.start_monitor()
        self.server.status = dict(type="active", activeFlags=["waitingOnInput"])
        self.check({"state": "final", "report": "Done", "done": True})
        self.assertFalse(self.server.messages)
        self.assertEqual(len(schedule.pending()), 1)
        self.server.status = {"type": "idle"}
        with patch.dict(os.environ, PATH=""):
            schedule.run_monitor(1)
        self.assertIn("Done", self.server.messages[0])
        self.assertEqual(schedule.pending(), [])

    def test_invalid_output_alerts_once_then_retries_from_last_good_state(self):
        self.start_monitor()
        self.check({"state": "20 of 80", "report": "", "done": False})
        with contextlib.redirect_stderr(io.StringIO()):
            self.check({"done": True}, 900)
            self.check({"done": True}, 1200)
        self.assertEqual(len(self.server.messages), 1)
        self.assertIn("Варка", self.server.messages[0])
        self.check({"state": "40 of 80", "report": "40 ready",
                    "done": False}, 1500)
        self.assertIn("20 of 80", self.input_text())
        self.assertEqual(len(self.server.messages), 2)

    def test_cancellation_during_check_discards_the_result(self):
        self.start_monitor()

        def cancel(*args):
            schedule.cancel("first", 1)
            return {"state": "late", "report": "Late", "done": True}

        with patch("agent_schedule.check_monitor", side_effect=cancel):
            schedule.run_monitor(1)
        self.assertFalse(self.server.messages)
        self.assertEqual(schedule.pending(), [])

    def test_lost_reply_after_final_report_does_not_repeat_it(self):
        self.start_monitor()
        self.server.drop_reply = True
        with self.assertRaises(ConnectionResetError):
            self.check({"state": "end", "report": "Done", "done": True})
        self.assertEqual(len(schedule.pending()), 1)
        with patch.dict(os.environ, PATH=""):
            schedule.run_monitor(1)
        self.assertEqual(len(self.server.messages), 1)
        self.assertEqual(schedule.pending(), [])

    def test_dispatch_starts_worker_and_delivers_other_reminders(self):
        self.start_monitor()
        schedule.add("first", 600, None, "Once", "Other task")
        with patch("subprocess.run") as command:
            schedule.dispatch(600)
        command.assert_called_once_with([
            "systemctl", "--user", "start", "--no-block",
            "agents-monitor@1.service",
        ], check=True)
        self.assertEqual(len(self.server.messages), 1)
        self.assertIn("Other task", self.server.messages[0])
