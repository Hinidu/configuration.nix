import contextlib
from datetime import datetime
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

import agent_schedule as schedule
import review


directory = Path(__file__).parent
panel_module = runpy.run_path(directory / "codex-panel.py")


class PanelTest(unittest.TestCase):
    def setUp(self):
        storage = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, XDG_STATE_HOME=storage))
        self.history = {}
        self.threads = None
        self.pending = {}
        self.status = "inProgress"
        self.entries = [
            dict(type="agentMessage", id="ask", text="",
                 questions=[dict(title="First?"), dict(title="Second?")])
        ]

    def pages(self, method, **params):
        if method == "thread/loaded/list":
            return []
        if method == "thread/list":
            if self.threads is not None:
                return self.threads
            active = self.status in ("inProgress", "unavailable")
            status = "active" if active else "idle"
            return [dict(id="test", cwd="/", name="Test", updatedAt=time.time(),
                         createdAt=0, historyMode="paginated",
                         status=dict(type=status))]
        if method == "thread/items/list":
            cursor = params["cursor"]
            start = 0
            if cursor:
                ids = [entry["id"] for entry in self.entries]
                start = ids.index(cursor["itemId"]) + 1
            return [dict(item=entry) for entry in self.entries[start:]]
        raise AssertionError(method)

    def call(self, method, **params):
        if self.status == "unavailable":
            raise panel_module["RequestError"]("Unavailable")
        self.assertEqual(method, "thread/turns/list")
        return {"data": [dict(id="turn", status=self.status)]}

    def session(self):
        sessions, _ = panel_module["session_list"](self, self.history)
        return sessions[0]

    def test_active_order_survives_updates(self):
        template, = self.pages("thread/list")
        older = dict(template, id="z", createdAt=1)
        newer = dict(template, id="a", createdAt=2)
        sibling = dict(template, id="b", createdAt=2)
        for recent_first in ([sibling, newer, older], [older, sibling, newer]):
            for minutes, thread in enumerate(recent_first):
                thread["updatedAt"] = time.time() - 60 * minutes
            self.threads = recent_first
            sessions, _ = panel_module["session_list"](self, self.history)
            self.assertEqual([session["id"] for session in sessions],
                             ["z", "a", "b"])

    def test_working_with_questions(self):
        session = self.session()
        self.assertEqual(session["state"], "working")
        self.assertEqual(session["needs"], "First?\nSecond?")

    def test_old_sessions_beyond_shortcuts_remain_clickable(self):
        self.status = "completed"
        self.entries = []
        template, = self.pages("thread/list")
        self.threads = [
            dict(template, id=f"thread-{number}", name=f"Task {number}",
                 updatedAt=time.time() - number * 86400)
            for number in range(1, 11)
        ]
        sessions, _ = panel_module["session_list"](self, self.history)
        self.assertEqual(len(sessions), 10)
        rows = self.rows(*sessions)
        ninth, = [line for line in rows if "Task 9" in line]
        tenth, = [line for line in rows if "Task 10" in line]
        self.assertIn("}9${color}", ninth)
        self.assertTrue(tenth.startswith("10\t${goto "))
        self.assertIn("10 д", "".join(rows))

    def rows(self, *sessions):
        if not sessions:
            sessions = [self.session()]
        panel = subprocess.check_output([
            "jq", "-r", "-L", directory, "--argjson", "columns", "34",
            "--argjson", "columnWidth", "8", "--argjson", "gotoOrigin", "0",
            "--argjson", "iconShift", "1", "--arg", "bodyColor", "ffffff",
            "--arg", "focusColor", "ffffff", "-f", directory / "panel.jq",
        ], input=json.dumps({"sessions": sessions}), text=True)
        return panel.splitlines()[2:]

    def test_unavailable_details_do_not_raise_a_hand(self):
        self.status = "unavailable"
        with contextlib.redirect_stderr(io.StringIO()):
            rows = "".join(self.rows())
        self.assertIn("Детали сессии недоступны", rows)
        self.assertNotIn("", rows)

    def test_shared_review(self):
        first = self.session()
        second = dict(first, id="other")
        with (
            tempfile.TemporaryDirectory() as storage,
            patch.object(review, "directory", return_value=Path(storage)),
            patch("review.socket_path", side_effect=Path(storage).joinpath),
        ):
            root = "/work/backend"
            review.save("test", [root], commits={root: ["first", "last"]})
            review.save("other", [root])
            review.socket_path("test").touch()
            panel_module["annotate_reviews"]([first, second], "test")
        self.assertTrue(first["focused"])
        self.assertFalse(second["focused"])
        self.assertIn(r"▶ backend · 2, ещё в сессии \#2", self.rows(first)[1])
        self.assertIn(r"· backend, ещё в сессии \#1", self.rows(second)[1])

    def test_hash_in_title_cannot_start_a_conky_comment(self):
        session = dict(self.session(), name="Fix #42")
        self.assertIn(r"Fix \#42", self.rows(session)[0])

    @patch("review.run")
    def test_only_confirmed_archives_close(self, run):
        server = Mock()
        server.pages.return_value = [{"id": "archived"}, {"id": "unrelated"}]
        with patch.object(review, "directory") as storage:
            storage.return_value.glob.return_value = [
                Path("archived.json"), Path("idle.json")
            ]
            panel_module["finish_archived"](server, [])
        run.assert_called_once_with("archived", "finish", [])

    def test_panel_shows_both_icons(self):
        rows = self.rows()
        self.assertIn("", rows[0])
        self.assertIn("", rows[1])

    def test_reply_then_free_text(self):
        reply = [{"questionItemId": '["request_user_input_async","ask",0]'}]
        self.entries.append(dict(type="userMessage", id="reply", content=[
            dict(text=f"<send_user_message_question_reply>{json.dumps(reply)}"
                      "</send_user_message_question_reply>")
        ]))
        self.assertEqual(self.session()["needs"], "Second?")
        self.entries.append(dict(type="userMessage", id="message",
                                 content=[dict(text="Carry on")]))
        self.assertEqual(self.session()["needs"], "")

    def finish(self, text):
        self.entries.append(dict(type="commandExecution", id="build"))
        self.session()
        self.entries.append(dict(type="agentMessage", id="final", text=text))
        self.status = "completed"
        return self.session()

    def test_final_question_replaces_cached_questions(self):
        session = self.finish("Deploy?")
        self.assertEqual(session["needs"], "Deploy?")
        self.assertEqual(session["state"], "blocked")

    def test_finished_without_question(self):
        self.assertEqual(self.finish("Done.")["state"], "done")

    def test_waits_follow_their_thread_in_deadline_order(self):
        now = int(datetime(2026, 12, 29, 14, 7).timestamp())
        schedule.add("test", now + 1800, 900, "Сборка", "Private")
        schedule.add("other", now + 60, None, "Hidden", "Another")
        first = schedule.add("test", now + 1380, None, "Выкладка $x", "Check")
        with patch("time.time", return_value=now):
            session = self.finish("Done.")
            self.assertEqual(session["state"], "scheduled")
            rows = self.rows(session)
            self.assertIn("", rows[0])
            text = "\n".join(rows)
            self.assertIn("14:30 · через 23 мин", text)
            self.assertIn("14:37 · раз в 15 мин", text)
            self.assertLess(text.index("Выкладка $$x"), text.index("Сборка"))
            self.assertNotIn("Private", text)
            self.assertNotIn("Hidden", text)
            for row in rows:
                if row.strip():
                    self.assertTrue(row.startswith("1\t"), row)
            schedule.cancel("test", first)
            self.assertNotIn("Выкладка", "".join(self.rows()))

    def test_waits_preserve_working_and_blocked_states(self):
        now = int(datetime(2026, 12, 29, 23, 55).timestamp())
        schedule.add("test", now + 600, None, "Завтра", "Check")
        with patch("time.time", return_value=now):
            working = self.session()
            self.assertEqual(working["state"], "working")
            self.assertIn("Завтра в 00:05", "".join(self.rows(working)))
            blocked = self.finish("Deploy?")
            self.assertEqual(blocked["state"], "blocked")
            rows = self.rows(blocked)
            self.assertIn("", rows[0])
            self.assertIn("Deploy?", "".join(rows))
            self.assertIn("Завтра в 00:05", "".join(rows))
        with patch("time.time", return_value=now + 720):
            self.assertIn("ждёт отправки", "".join(self.rows()))

    def test_long_wait_and_a_daily_schedule(self):
        now = int(datetime(2026, 12, 29, 8, 59, 59).timestamp())
        schedule.add("test", now + 28801, None, "Сегодня", "Check")
        schedule.add("test", now + 172801, 86400, "Дальше", "Check")
        with patch("time.time", return_value=now):
            text = "".join(self.rows())
            self.assertIn("17:00 · через 8 ч 1 мин", text)
            self.assertIn("31.12 09:00 · раз в день", text)

    def test_interrupted(self):
        self.session()
        self.status = "interrupted"
        self.assertEqual(self.session()["needs"], "")


if __name__ == "__main__":
    unittest.main()
