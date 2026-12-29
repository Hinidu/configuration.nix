"""Exercise scheduling across restarts with a temporary state directory."""

import contextlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import agent_schedule as schedule
from codex_server import RequestError


script = Path(__file__).with_name("agent_schedule.py")


class ScheduleTest(unittest.TestCase):
    def setUp(self):
        storage = tempfile.TemporaryDirectory()
        self.addCleanup(storage.cleanup)
        self.enterContext(patch.dict(
            os.environ, XDG_STATE_HOME=storage.name, CODEX_THREAD_ID="first",
            CODEX_HOME=storage.name,
        ))

    def cli(self, *args, success=True):
        result = subprocess.run(
            [sys.executable, "-B", script, *args],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode == 0, success, result.stderr)
        return result.stdout if success else result.stderr

    def test_restart_and_cancel(self):
        self.cli("add", "--at", "2099-02-03 04:05", "--title", "Проверка",
                 "Private prompt")
        listing = self.cli("list")
        self.assertIn("2099-02-03 04:05", listing)
        self.assertIn("Проверка", listing)
        self.assertNotIn("Private prompt", listing)
        with patch.dict(os.environ, CODEX_THREAD_ID="second"):
            self.assertNotIn("Проверка", self.cli("list"))
            self.cli("cancel", "1", success=False)
        self.cli("cancel", "1")
        self.assertNotIn("Проверка", self.cli("list"))
        self.cli("cancel", "1", success=False)

    def test_reject_invalid_schedules(self):
        for options in (
            [], ["--in", "-1m"], ["--every", "0h"], ["--in", "20"],
            ["--at", "2001-01-01 00:00"], ["--at", "2099-02-30 12:00"],
            ["--in", "5m", "--at", "2099-02-03 04:05"],
        ):
            with self.subTest(options=options):
                self.cli("add", *options, "--title", "Check", "Test",
                         success=False)
        self.cli("add", "--every", "1d", "--title", "Check", " ",
                 success=False)
        del os.environ["CODEX_THREAD_ID"]
        self.cli("add", "--in", "1m", "--title", "Check", "Test",
                 success=False)
        self.assertNotIn("Check", self.cli("list"))

    def test_catch_up_once_without_shifting_interval(self):
        schedule.add("first", 600, 300, "Repeat", "Check again")
        schedule.add("first", 1200, None, "Once", "Check once")
        schedule.add("second", 2400, None, "Later", "Future")
        server = LocalServer()
        self.dispatch(server, 1850)
        self.dispatch(server, 1851)
        self.assertEqual(len(server.messages), 2)
        self.assertIn("Check again", server.messages[0])
        self.assertIn("Check once", server.messages[1])
        self.assertEqual([task["due"] for task in schedule.pending()],
                         [2100, 2400])
        self.dispatch(server, 2100)
        self.assertEqual(len(server.messages), 3)
        self.assertIn("Check again", server.messages[-1])

    def test_default_interval_and_initial_delay(self):
        before = int(time.time())
        self.cli("add", "--every", "1h", "--title", "One", "Check")
        self.cli("add", "--in", "15m", "--every", "1d",
                 "--title", "Two", "Check")
        earlier, later = schedule.pending()
        after = int(time.time())
        self.assertTrue(before + 900 <= earlier["due"] <= after + 960)
        self.assertEqual(earlier["period"], 86400)
        self.assertTrue(before + 3600 <= later["due"] <= after + 3660)

    def dispatch(self, server, now):
        with patch("agent_schedule.connect",
                   return_value=contextlib.nullcontext(server)):
            schedule.dispatch(now)

    def test_offline_and_failed_resume_do_not_drop_a_task(self):
        schedule.add("first", 600, None, "Cold", "Start")
        server = LocalServer()
        server.status = {"type": "notLoaded"}
        server.resume_error = True
        with contextlib.redirect_stderr(io.StringIO()) as errors:
            schedule.dispatch(700)  # No socket under the temporary CODEX_HOME.
            self.dispatch(server, 800)
        self.assertIn("resume failed", errors.getvalue())
        self.assertEqual(server.messages, [])
        self.assertEqual(len(schedule.pending()), 1)
        server.resume_error = False
        self.dispatch(server, 900)
        self.assertEqual(len(server.messages), 1)
        self.assertEqual(schedule.pending(), [])

    def test_do_not_answer_approval_or_revive_archive(self):
        schedule.add("first", 600, None, "Review", "Check")
        server = LocalServer()
        server.status = {"type": "active", "activeFlags": ["waitingOnApproval"]}
        self.dispatch(server, 600)
        server.archived = True
        server.status = {"type": "notLoaded"}
        with contextlib.redirect_stderr(io.StringIO()):
            self.dispatch(server, 700)
        self.assertEqual(server.messages, [])
        self.assertEqual(server.status["type"], "notLoaded")

    def test_lost_acknowledgement_after_dispatch(self):
        schedule.add("first", 600, None, "Once", "Check")
        server = LocalServer()
        server.drop_reply = True
        with contextlib.redirect_stderr(io.StringIO()):
            self.dispatch(server, 600)
        self.assertEqual(len(schedule.pending()), 1)
        self.dispatch(server, 660)
        self.assertEqual(len(server.messages), 1)
        self.assertEqual(schedule.pending(), [])

    def test_no_backlog_during_a_long_turn(self):
        schedule.add("first", 600, 60, "Repeat", "Check")
        server = LocalServer()
        server.status = {"type": "active", "activeFlags": []}
        self.dispatch(server, 600)
        self.dispatch(server, 660)
        self.assertEqual(len(server.messages), 1)
        server.queue.clear()
        self.dispatch(server, 850)
        self.assertEqual(len(server.messages), 2)
        self.assertEqual(schedule.pending()[0]["due"], 900)


class LocalServer:
    """Stand in for the local app-server without sending a real user turn."""

    def __init__(self):
        self.status = {"type": "idle"}
        self.archived = self.resume_error = self.drop_reply = False
        self.cwd = "/"
        self.messages = []
        self.queue = []
        self.turns = []

    def pages(self, method, **params):
        if method == "thread/list":
            assert params["includedThreadIds"] == ["first"]
            assert params["archived"] is False
            if self.archived:
                return []
            return [{"id": "first", "status": self.status, "cwd": self.cwd}]
        if method == "thread/queue/list":
            return self.queue
        raise AssertionError(method)

    def call(self, method, **params):
        assert params["threadId"] == "first"
        if method == "thread/resume":
            if self.resume_error:
                raise RequestError("resume failed")
            self.status = {"type": "idle"}
            return {"thread": {"id": "first", "status": self.status}}
        if method == "thread/turns/list":
            return {"data": self.turns}
        if method != "thread/queue/add":
            raise AssertionError(method)
        assert self.status["type"] != "notLoaded"
        self.messages.append(params["input"][0]["text"])
        client_id = params["clientUserMessageId"]
        submission = {"clientUserMessageId": client_id}
        if self.status["type"] == "active":
            self.queue.append(submission)
        else:
            message = {"type": "userMessage", "clientId": client_id}
            self.turns.insert(0, {"items": [message]})
        if self.drop_reply:
            self.drop_reply = False
            raise ConnectionResetError("lost reply")
        return {"queuedSubmission": submission}
