"""Per-thread Git worktrees registered for review in Fugitive."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import tempfile
import time


def directory():
    return Path(os.environ["XDG_RUNTIME_DIR"]) / "agents-review"


def state_path(thread):
    if not re.fullmatch(r"[a-zA-Z0-9-]+", thread):
        raise ValueError(f"Invalid Codex thread ID: {thread!r}")
    return directory() / f"{thread}.json"


def repositories(thread):
    try:
        return json.loads(state_path(thread).read_text())
    except FileNotFoundError:
        return []


def save(thread, roots):
    path = state_path(thread)
    if not roots:
        path.unlink(missing_ok=True)
        return
    with tempfile.NamedTemporaryFile(
        mode="w", dir=directory(), delete=False
    ) as pending:
        json.dump(roots, pending)
    os.replace(pending.name, path)


def root(path):
    output = subprocess.check_output(
        ["git", "-C", path, "rev-parse", "--show-toplevel"], text=True
    )
    return str(Path(output.removesuffix("\n")).resolve(strict=True))


def running(address):
    if not address.exists():
        return False
    with socket.socket(socket.AF_UNIX) as connection:
        connection.settimeout(1)
        try:
            connection.connect(str(address))
        except (FileNotFoundError, ConnectionRefusedError):
            return False
        return True


def refresh(address):
    result = subprocess.run(
        ["nvim", "--server", str(address), "--remote-expr",
         "luaeval('sync_review()')"],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        timeout=10,
    )
    if result.returncode or result.stdout.strip() != "ok":
        raise RuntimeError(result.stdout)


def launch(thread, roots):
    address = state_path(thread).with_suffix(".sock")
    address.unlink(missing_ok=True)
    instance = "jump-" + thread if os.getenv("REVIEW_JUMP") else thread
    process = subprocess.Popen(
        ["kitty", "--class", "AgentReview", "--name", instance,
         "--title", f"Review {thread}", "--directory", roots[0],
         "nvim", "-c", f"luafile {Path(__file__).with_suffix('.lua')}"],
        env=dict(os.environ, CODEX_THREAD_ID=thread,
                 REVIEW_STATE=str(state_path(thread)),
                 REVIEW_SOCKET=str(address)),
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL, start_new_session=True,
    )

    for _ in range(100):
        if running(address):
            return
        if process.poll() is not None:
            raise RuntimeError("Kitty exited before Fugitive started")
        time.sleep(0.1)
    raise TimeoutError("Fugitive did not start within 10 seconds")


def run(thread, action, paths):
    directory().mkdir(mode=0o700, exist_ok=True)
    with state_path(thread).with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        previous = repositories(thread)
        roots = previous.copy()
        if action == "add":
            roots.extend(root(path) for path in paths or ["."])
            roots = list(dict.fromkeys(roots))
        elif action == "show":
            if not roots:
                roots = [root(".")]
        elif action == "finish":
            removed = {root(path) for path in paths} if paths else set(roots)
            roots = [repo for repo in roots if repo not in removed]
        else:
            raise ValueError(f"Unknown review action: {action}")

        save(thread, roots)
        address = state_path(thread).with_suffix(".sock")
        if running(address):
            try:
                refresh(address)
            except Exception:
                save(thread, previous)
                raise
        elif action == "show":
            launch(thread, roots)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("add").add_argument("paths", nargs="*")
    commands.add_parser("show")
    commands.add_parser("finish").add_argument("paths", nargs="*")
    args = parser.parse_args()
    if not os.getenv("CODEX_THREAD_ID"):
        parser.error("Run inside a Codex thread (CODEX_THREAD_ID is missing)")
    run(os.environ["CODEX_THREAD_ID"], args.action, getattr(args, "paths", []))
