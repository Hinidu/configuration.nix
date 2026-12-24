"""Review questions go only to the thread owning the review."""

import unittest
from unittest.mock import Mock, call

from codex_server import send_question


class QuestionTest(unittest.TestCase):
    def setUp(self):
        self.server = Mock()
        self.status = {"type": "idle"}
        self.turn = {"id": "current", "status": "inProgress"}
        self.server.call.side_effect = [
            {"thread": {"id": "one", "status": self.status}},
            {"data": [self.turn]},
            {"turnId": "current"},
        ]

    def send(self):
        send_question(self.server, "one", "Почему?")

    def test_idle(self):
        self.send()
        self.assertEqual(self.server.call.call_args_list, [
            call("thread/read", threadId="one"),
            call("turn/start", threadId="one",
                 input=[{"type": "text", "text": "Почему?"}]),
        ])

    def test_busy(self):
        self.status.update(type="active", activeFlags=[])
        self.send()
        self.server.call.assert_called_with(
            "turn/steer", threadId="one", expectedTurnId="current",
            input=[{"type": "text", "text": "Почему?"}],
        )

    def test_turn_changed(self):
        self.status.update(type="active", activeFlags=[])
        self.turn["status"] = "completed"
        with self.assertRaisesRegex(ValueError, "changed"):
            self.send()
        self.assertEqual(self.server.call.call_count, 2)

    def test_blocked(self):
        for state in ("notLoaded", "systemError", "active"):
            self.setUp()
            self.status.update(type=state, activeFlags=["waitingOnApproval"])
            with self.assertRaises(ValueError):
                self.send()
            self.assertEqual(self.server.call.call_count, 1)
