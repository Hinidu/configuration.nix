"""Exercise interleaved sessions without touching a real remote or registry."""

import os
from pathlib import Path
import subprocess
import time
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

    def interleave(self):
        first = self.commit("one", "A1")
        self.commit("two", "B1", "b", "second")
        middle = self.commit("one", "A2")
        self.commit("two", "B2", "b")
        last = self.commit("one", "A3")
        with patch("review.launch"):
            for thread in ["one", "two"]:
                review.run(thread, "show", [])
        return [first, middle, last]

    def test_push_only_approved(self):
        approved = self.interleave()
        tree = git(self.repo, "rev-parse", "HEAD^{tree}")
        tip = review.prepare("one", self.repo, approved)
        self.assertEqual(git(self.repo, "rev-parse", "HEAD^{tree}"), tree)
        git(self.repo, "push", "origin", tip + ":refs/heads/main")
        self.assertEqual(git(self.remote, "log", "--format=%s"),
                         "A3\nA2\nA1\nBase")
        self.assertEqual(git(self.repo, "log", "--format=%s", "@{u}.."),
                         "B2\nB1")
        remaining = review.load("two")["commits"][self.repo]
        self.assertEqual(review.prepare("two", self.repo, remaining),
                         git(self.repo, "rev-parse", "HEAD"))

    def test_reject_stale_and_dirty(self):
        approved = self.interleave()
        with self.assertRaisesRegex(ValueError, "exact session"):
            review.prepare("one", self.repo, approved[:-1])
        (Path(self.repo) / "new").touch()
        with self.assertRaisesRegex(ValueError, "clean"):
            review.prepare("one", self.repo, approved)
        self.assertEqual(git(self.repo, "rev-parse", "HEAD"), approved[-1])

    def test_dependent_edits(self):
        first = self.commit("one", "First")
        self.commit("two", "Other", "shared")
        last = self.commit("one", "Last", "shared")
        with patch("review.launch"):
            review.run("one", "show", [])
        before = review.load("one")
        with self.assertRaisesRegex(ValueError, "replay|diff"):
            review.prepare("one", self.repo, [first, last])
        self.assertEqual(review.load("one"), before)
        self.assertEqual(git(self.repo, "rev-parse", "HEAD"), last)

    def test_interrupted_save(self):
        approved = self.interleave()
        with patch("review.save", side_effect=OSError("full")):
            with self.assertRaisesRegex(OSError, "full"):
                review.prepare("one", self.repo, approved)
        with review.locked():
            self.assertFalse((review.directory() / "pending").exists())
            self.assertEqual(review.load("two")["commits"][self.repo][-1],
                             git(self.repo, "rev-parse", "HEAD"))

    def test_live_editor(self):
        approved = self.interleave()
        address = review.socket_path("two")
        address.parent.mkdir(exist_ok=True)
        command = ["nvim", "--headless", "-i", "NONE", "-n"]
        if plugin := os.getenv("FUGITIVE_RTP"):
            command.extend(["-u", "NONE", "--cmd", f"set rtp^={plugin}",
                            "-c", "runtime plugin/fugitive.vim"])
        editor = subprocess.Popen(
            [*command, "-c", "luafile review.lua"], cwd=Path(__file__).parent,
            env=dict(os.environ, REVIEW_STATE=str(review.state_path("two")),
                     REVIEW_SOCKET=str(address)),
        )
        self.addCleanup(editor.wait, timeout=5)
        self.addCleanup(editor.terminate)
        for attempt in range(100):
            if review.running(address):
                break
            time.sleep(0.05)
        self.assertTrue(review.running(address))

        def query(expression):
            return subprocess.check_output(
                ["nvim", "--server", address, "--remote-expr", expression],
                stderr=subprocess.STDOUT, timeout=5, text=True,
            ).strip()

        query(r'''execute('normal ' .. "\<C-n>")''')
        self.assertEqual(query("t:review_position.row"), "2")
        previous = query("t:review_branch.commits[0]")
        review.prepare("one", self.repo, approved)
        current = review.load("two")["commits"][self.repo][0]
        self.assertNotEqual(previous, current)
        self.assertEqual(query("t:review_branch.commits[0]"), current)
        self.assertEqual(query("t:review_position.row"), "2")
        self.assertEqual(query("getpid()"), str(editor.pid))
        self.assertEqual(query("getline(1)"), "B1")

    def test_branch_review_follows_reordered_history(self):
        approved = self.interleave()
        with patch("review.launch"):
            review.run("three", "show", [self.repo], base="origin/main")
        review.prepare("one", self.repo, approved)
        view = review.load("three")["branches"][self.repo]
        self.assertEqual(view, review.comparison(self.repo, "origin/main"))

    def test_unknown_owner(self):
        approved = self.interleave()
        review.run("two", "finish", [])
        with self.assertRaisesRegex(ValueError, "Unregistered"):
            review.prepare("one", self.repo, approved)
        self.assertEqual(git(self.repo, "rev-parse", "HEAD"), approved[-1])

    def test_feature_review_survives_an_earlier_push(self):
        first = self.commit("one", "A1")
        git(self.repo, "push", "origin", first + ":refs/heads/main")
        self.commit("two", "B1")
        last = self.commit("one", "A2")
        with patch("review.launch"):
            review.run("one", "show", [])
        tip = review.prepare("one", self.repo, [first, last])
        self.assertEqual(git(self.repo, "rev-parse", tip + "^"), first)
        self.assertEqual(git(self.repo, "show", "-s", "--format=%s", tip),
                         "A2")
