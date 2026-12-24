"""Exercise interleaved sessions without touching a real remote or registry."""

import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import review
from review_git import git


class PublishTest(unittest.TestCase):
    def setUp(self):
        storage = tempfile.TemporaryDirectory()
        self.addCleanup(storage.cleanup)
        self.directory = Path(storage.name)
        environment = patch.dict(
            os.environ, XDG_RUNTIME_DIR=storage.name,
            XDG_STATE_HOME=str(self.directory / "state"),
            XDG_CACHE_HOME=storage.name, GIT_CONFIG_GLOBAL="/dev/null",
        )
        environment.start()
        self.addCleanup(environment.stop)
        self.repo = str(self.directory / "local")
        self.remote = str(self.directory / "remote")
        git(storage.name, "init", "-q", "-b", "main", self.repo)
        git(storage.name, "init", "-q", "--bare", "-b", "main", self.remote)
        git(self.repo, "config", "user.email", "test@example.org")
        git(self.repo, "config", "user.name", "Test")
        git(self.repo, "commit", "--allow-empty", "-m", "Base")
        git(self.repo, "remote", "add", "origin", self.remote)
        git(self.repo, "push", "-qu", "origin", "main")

    def commit(self, thread, subject, *names):
        files = [Path(self.repo) / name for name in names or [thread]]
        for file in files:
            file.write_text(subject)
        return review.record(thread, self.repo, paths=files,
                             messages=[subject, "Explanation"])

    def test_commit_only_selected_files(self):
        (Path(self.repo) / "other").write_text("staged")
        git(self.repo, "add", "other")
        revision = self.commit("one", "First", "a [file]")
        self.assertEqual(git(self.repo, "ls-tree", "--name-only", revision),
                         "a [file]")
        self.assertEqual(git(self.repo, "diff", "--cached", "--name-only"),
                         "other")
        with self.assertRaisesRegex(ValueError, "staged"):
            self.commit("one", "Second", "other")
        self.assertEqual(review.load("one")["commits"][self.repo], [revision])
