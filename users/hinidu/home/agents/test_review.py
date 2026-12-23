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
        environment = patch.dict(os.environ, XDG_RUNTIME_DIR=storage.name)
        environment.start()
        self.addCleanup(environment.stop)

    def test_registration(self):
        nested = self.backend / "src"
        nested.mkdir()
        review.run("one", "add", [nested, self.frontend])
        review.run("one", "add", [self.backend])
        self.assertEqual(review.repositories("one"),
                         [str(self.backend), str(self.frontend)])
        self.assertEqual(review.repositories("two"), [])

    @patch("review.launch")
    def test_fallback(self, launch):
        with patch("review.root", return_value=str(self.backend)) as root:
            review.run("one", "show", [])
        root.assert_called_once_with(".")
        launch.assert_called_once_with("one", [str(self.backend)])


if __name__ == "__main__":
    unittest.main()
