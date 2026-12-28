"""Run agents-browser from PATH against a local site and a disposable HOME."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import select
import subprocess
import tempfile
import threading
import unittest


class LocalSite(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(b"""
            <input id="name">
            <button onclick="localStorage.name =
                document.querySelector('input').value">Save</button>
            <p id="saved"></p>
            <script>
              document.querySelector('p').textContent = localStorage.name
            </script>
        """)

    def log_message(self, *args):
        pass


class BrowserTest(unittest.TestCase):
    def setUp(self):
        storage = tempfile.TemporaryDirectory()
        self.addCleanup(storage.cleanup)
        self.home = Path(storage.name)
        self.env = dict(HOME=storage.name, PATH=os.environ["PATH"],
                        TMPDIR=storage.name, LANG="C.UTF-8")
        site = ThreadingHTTPServer(("127.0.0.1", 0), LocalSite)
        self.addCleanup(site.server_close)
        threading.Thread(target=site.serve_forever, daemon=True).start()
        self.addCleanup(site.shutdown)
        self.url = f"http://127.0.0.1:{site.server_port}/"

    def browser(self, *args, commands=""):
        return subprocess.run(
            ["agents-browser", *args], env=self.env, text=True,
            input=commands, capture_output=True, timeout=20,
        )

    def test_persistent_profile_and_private_screenshots(self):
        save = self.browser(self.url, commands="""
            fill ["#name", "Richmond FC"]
            click button
        """)
        self.assertEqual(save.returncode, 0, save.stderr)
        read = self.browser(self.url, commands="""
            snapshot
            screenshot #saved
        """)
        self.assertEqual(read.returncode, 0, read.stderr)
        self.assertIn("Richmond FC", read.stdout)
        picture = Path(read.stdout.splitlines()[-1])
        self.assertTrue(picture.read_bytes().startswith(b"\x89PNG"))
        self.assertEqual(picture.parent.stat().st_mode & 0o077, 0)
        profile = self.home / ".local/share/agents-browser"
        self.assertTrue((profile / "Default").is_dir())
        self.assertEqual(profile.stat().st_mode & 0o077, 0)
        self.assertFalse((self.home / ".config/google-chrome").exists())

    def test_busy_profile_blocks_login_and_background_commands(self):
        with subprocess.Popen(
            ["agents-browser", self.url], env=self.env, text=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        ) as active:
            try:
                active.stdin.write("eval document.title || 'ready'\n")
                active.stdin.flush()
                self.assertTrue(select.select([active.stdout], [], [], 10)[0])
                self.assertIn("ready", active.stdout.readline())
                for args in [[], ["login"]]:
                    attempt = self.browser(*args)
                    self.assertNotEqual(attempt.returncode, 0)
                    self.assertIn("busy", attempt.stderr)
                active.stdin.write("quit\n")
                active.stdin.flush()
                self.assertEqual(active.wait(timeout=3), 0)
            finally:
                active.communicate(timeout=10)

    def test_stop_batch_on_invalid_tab(self):
        result = self.browser(self.url, commands="tab 2\nscreenshot\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("tab 2", result.stderr)
        self.assertNotIn(".png", result.stdout)

    def test_reject_browser_flags_as_login_urls(self):
        result = self.browser("login", "--user-data-dir=/tmp")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("URL", result.stderr)

    def test_refuse_link_to_personal_profile(self):
        personal = self.home / ".config/google-chrome"
        personal.mkdir(parents=True)
        profile = self.home / ".local/share/agents-browser"
        profile.parent.mkdir(parents=True)
        profile.symlink_to(personal)
        attempt = self.browser(self.url)
        self.assertNotEqual(attempt.returncode, 0)
        self.assertIn("symlink", attempt.stderr)
        self.assertEqual(list(personal.iterdir()), [])
