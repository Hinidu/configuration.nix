"""Per-thread Git worktrees registered for review in Fugitive."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile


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


def launch(thread, roots):
    subprocess.Popen(
        ["kitty", "--class", "AgentReview", "--name", thread,
         "--title", f"Review {thread}", "--directory", roots[0],
         "nvim", "-c", f"luafile {Path(__file__).with_suffix('.lua')}"],
        env=dict(os.environ, CODEX_THREAD_ID=thread,
                 REVIEW_STATE=str(state_path(thread))),
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL, start_new_session=True,
    )


def run(thread, action, paths):
    directory().mkdir(mode=0o700, exist_ok=True)
    with state_path(thread).with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        roots = repositories(thread)
        if action == "add":
            roots.extend(root(path) for path in paths or ["."])
            save(thread, list(dict.fromkeys(roots)))
        elif action == "show":
            if not roots:
                roots = [root(".")]
                save(thread, roots)
            launch(thread, roots)
        else:
            raise ValueError(f"Unknown review action: {action}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("add").add_argument("paths", nargs="*")
    commands.add_parser("show")
    args = parser.parse_args()
    if not os.getenv("CODEX_THREAD_ID"):
        parser.error("Run inside a Codex thread (CODEX_THREAD_ID is missing)")
    run(os.environ["CODEX_THREAD_ID"], args.action, getattr(args, "paths", []))
