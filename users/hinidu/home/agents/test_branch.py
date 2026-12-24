"""Exercise the real Neovim/Fugitive review against disposable Git history."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import review


class BranchTest(unittest.TestCase):
    def setUp(self):
        storage = tempfile.TemporaryDirectory()
        self.addCleanup(storage.cleanup)
        self.runtime = Path(storage.name)
        self.repo = self.runtime / "a project"
        self.repo.mkdir()
        environment = patch.dict(
            os.environ, XDG_RUNTIME_DIR=storage.name,
            XDG_STATE_HOME=str(self.runtime / "state"),
            XDG_CACHE_HOME=storage.name,
            NVIM_LOG_FILE=str(self.runtime / "nvim.log"),
        )
        environment.start()
        self.addCleanup(environment.stop)
        self.git("init", "-q", "-b", "main")
        self.file = self.repo / "a file"
        self.file.write_text("before\n")
        self.commit("Base")
        self.git("switch", "-qc", "topic")
        self.file.write_text("after\n")
        (self.repo / "новый").write_text("new\n")
        self.commit("First", "Explain the first change.")
        self.file.unlink()
        self.commit("Second")
        self.commit("Empty")
        review.run("one", "add", [self.repo])

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-C", self.repo, *args], text=True
        ).strip()

    def commit(self, title, body=""):
        self.git("add", ".")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.org",
                 "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty",
                 "-m", title, "-m", body)

    @patch("review.launch")
    def test_branch_state(self, launch):
        review.run("one", "show", [self.repo], base="main")
        state = review.load("one")
        branch = state["branches"][str(self.repo)]
        self.assertEqual(branch["base"], self.git("rev-parse", "main"))
        self.assertEqual(branch["tip"], self.git("rev-parse", "HEAD"))
        with self.assertRaisesRegex(ValueError, "missing"):
            review.run("one", "show", [self.repo], base="missing")
        self.assertEqual(review.load("one"), state)
        other = self.runtime / "other"
        self.git("init", "-q", other)
        review.run("one", "add", [other])
        review.run("one", "show", [])
        self.assertEqual(review.load("one")["branches"], state["branches"])
        review.run("one", "show", [self.repo], status=True)
        self.assertFalse(review.load("one")["branches"])
        self.assertEqual(
            review.repositories("one"), [str(self.repo), str(other)]
        )

    @patch("review.launch")
    def test_session_commits(self, launch):
        first = self.git("rev-parse", "HEAD~2")
        last = self.git("rev-parse", "HEAD")
        review.record("one", str(self.repo), first)
        review.run("one", "show", [])
        review.record("one", str(self.repo), last)
        review.run("one", "show", [])
        view = review.load("one")["branches"][str(self.repo)]
        self.assertEqual(view["commits"], [first, last])
        self.assertEqual(view["start"], 2)
        with self.assertRaisesRegex(ValueError, "another session"):
            review.record("two", str(self.repo), first)

    @patch("review.launch")
    def test_navigation(self, launch):
        review.run("one", "show", [self.repo], base="main")
        directory = Path(__file__).resolve().parent
        command = ["nvim", "--headless", "-i", "NONE", "-n"]
        if plugin := os.getenv("FUGITIVE_RTP"):
            command.extend(["-u", "NONE", "--cmd", f"set rtp^={plugin}",
                            "-c", "runtime plugin/fugitive.vim"])
        result = subprocess.run(
            [*command, "-c", "luafile test_branch.lua"],
            cwd=directory, capture_output=True, text=True, timeout=15,
            env=dict(os.environ, REVIEW_STATE=str(review.state_path("one")),
                     REVIEW_SOCKET=str(self.runtime / "test.sock")),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("navigation passed", result.stderr)
