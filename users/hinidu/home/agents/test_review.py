import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import review


class ReviewTest(unittest.TestCase):
    def setUp(self):
        storage = tempfile.TemporaryDirectory()
        self.addCleanup(storage.cleanup)
        self.runtime = Path(storage.name)
        self.backend = self.runtime / "back end"
        self.frontend = self.runtime / "front|end"
        for repo in [self.backend, self.frontend]:
            subprocess.run(["git", "init", "-q", repo], check=True)
        environment = patch.dict(
            os.environ, XDG_RUNTIME_DIR=storage.name,
            XDG_STATE_HOME=str(self.runtime / "state"),
        )
        environment.start()
        self.addCleanup(environment.stop)

    def test_persistent_registry(self):
        review.run("one", "add", [self.backend])
        self.assertTrue(review.state_path("one").is_relative_to(
            self.runtime / "state"
        ))
        with patch.dict(os.environ, XDG_RUNTIME_DIR="/run/new"):
            self.assertEqual(review.repositories("one"), [str(self.backend)])
            self.assertEqual(review.socket_path("one").parent,
                             Path("/run/new/agents-review"))

    def test_registration(self):
        nested = self.backend / "src"
        nested.mkdir()
        review.run("one", "add", [nested, self.frontend])
        review.run("one", "add", [self.backend])
        self.assertEqual(review.repositories("one"),
                         [str(self.backend), str(self.frontend)])
        self.assertEqual(review.repositories("two"), [])

    @patch("review.running", return_value=True)
    @patch("review.refresh")
    def test_finish(self, refresh, running):
        review.run("one", "add", [self.backend, self.frontend])
        review.run("one", "finish", [self.backend])
        self.assertEqual(review.repositories("one"), [str(self.frontend)])
        refresh.side_effect = RuntimeError("Unsaved changes")
        with self.assertRaisesRegex(RuntimeError, "Unsaved"):
            review.run("one", "finish", [])
        self.assertEqual(review.repositories("one"), [str(self.frontend)])
        refresh.side_effect = None
        review.run("one", "finish", [])
        self.assertFalse(review.state_path("one").exists())

    @patch("review.launch")
    def test_fallback(self, launch):
        with patch("review.root", return_value=str(self.backend)) as root:
            review.run("one", "show", [])
        root.assert_called_once_with(".")
        launch.assert_called_once_with("one", [str(self.backend)])


if __name__ == "__main__":
    unittest.main()
