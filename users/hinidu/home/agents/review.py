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


def load(thread):
    try:
        state = json.loads(state_path(thread).read_text())
    except FileNotFoundError:
        state = []
    # Existing status-only sessions store just the ordered list of roots.
    if isinstance(state, list):
        return {"roots": state, "branches": {}}
    return state


def repositories(thread):
    return load(thread)["roots"]


def save(thread, roots, branches=None):
    path = state_path(thread)
    if not roots:
        path.unlink(missing_ok=True)
        return
    state = {"roots": roots, "branches": branches} if branches else roots
    with tempfile.NamedTemporaryFile(
        mode="w", dir=directory(), delete=False
    ) as pending:
        json.dump(state, pending)
    os.replace(pending.name, path)


def comparison(repo, target):
    def git(*arguments):
        result = subprocess.run(
            ["git", "-C", repo, *arguments], text=True, capture_output=True
        )
        if result.returncode:
            raise ValueError(
                f"Cannot compare {repo} against {target}: "
                f"{result.stderr.strip() or 'no common ancestor'}"
            )
        return result.stdout.strip()

    revision = git("rev-parse", "--verify", "--end-of-options",
                   target + "^{commit}")
    tip = git("rev-parse", "--verify", "HEAD")
    base = git("merge-base", revision, tip)
    return {"target": target, "tip": tip, "base": base}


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


def refresh(address, *, branches):
    # Old editors interpret a registry with branch metadata as an empty
    # list and would close every tab. Only use the new RPC for that format.
    method = "sync_branch_review" if branches else "sync_review"
    result = subprocess.run(
        ["nvim", "--server", str(address), "--remote-expr",
         f"luaeval('{method}()')"],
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


def run(thread, action, paths, *, base=None, status=False):
    directory().mkdir(mode=0o700, exist_ok=True)
    with state_path(thread).with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        previous = load(thread)
        roots = previous["roots"].copy()
        branches = previous["branches"].copy()
        if action == "add":
            roots.extend(root(path) for path in paths or ["."])
            roots = list(dict.fromkeys(roots))
        elif action == "show":
            if base is not None or status:
                repo = root(paths[0] if paths else ".")
                if repo not in roots:
                    roots.append(repo)
                if status:
                    branches.pop(repo, None)
                else:
                    branches[repo] = comparison(repo, base)
            elif paths:
                raise ValueError("Specify --base or --status for a repository")
            elif not roots:
                roots = [root(".")]
        elif action == "finish":
            removed = {root(path) for path in paths} if paths else set(roots)
            roots = [repo for repo in roots if repo not in removed]
            for repo in removed:
                branches.pop(repo, None)
        else:
            raise ValueError(f"Unknown review action: {action}")

        save(thread, roots, branches)
        address = state_path(thread).with_suffix(".sock")
        if running(address):
            try:
                refresh(address, branches=branches)
            except Exception:
                save(thread, **previous)
                raise
        elif action == "show":
            launch(thread, roots)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("add").add_argument("paths", nargs="*")
    show = commands.add_parser("show")
    mode = show.add_mutually_exclusive_group()
    mode.add_argument("--base", help="Review commits up to HEAD")
    mode.add_argument("--status", action="store_true", help="Use Git status")
    show.add_argument("repo", nargs="?", help="Repo for --base or --status")
    commands.add_parser("finish").add_argument("paths", nargs="*")
    args = parser.parse_args()
    if not os.getenv("CODEX_THREAD_ID"):
        parser.error("Run inside a Codex thread (CODEX_THREAD_ID is missing)")
    thread = os.environ["CODEX_THREAD_ID"]
    if args.action == "show":
        run(thread, "show", [args.repo] if args.repo else [],
            base=args.base, status=args.status)
    else:
        run(thread, args.action, args.paths)
