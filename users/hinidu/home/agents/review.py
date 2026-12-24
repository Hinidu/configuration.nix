"""Per-thread Git worktrees registered for review in Fugitive."""

import argparse
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
import time

from review_git import checkout, create_commit, git, plan


def directory():
    home = os.getenv("XDG_STATE_HOME") or Path.home() / ".local/state"
    return Path(home) / "agents-review"


def socket_path(thread):
    runtime = Path(os.environ["XDG_RUNTIME_DIR"]) / "agents-review"
    return runtime / state_path(thread).with_suffix(".sock").name


@contextmanager
def locked():
    # A reorder can change several sessions in a single repository.
    directory().mkdir(mode=0o700, parents=True, exist_ok=True)
    with (directory() / "registry.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        recover()
        yield


def state_path(thread):
    if not re.fullmatch(r"[a-zA-Z0-9-]+", thread):
        raise ValueError(f"Invalid Codex thread ID: {thread!r}")
    return directory() / f"{thread}.json"


def load(thread):
    try:
        state = json.loads(state_path(thread).read_text())
    except FileNotFoundError:
        return {"roots": [], "branches": {}, "commits": {}}
    return state


def repositories(thread):
    return load(thread)["roots"]


def save(thread, roots, branches=None, commits=None):
    path = state_path(thread)
    if not roots:
        path.unlink(missing_ok=True)
        return
    state = {"roots": roots, "branches": branches or {},
             "commits": commits or {}}
    write_json(path, state)


def write_json(path, state):
    with tempfile.NamedTemporaryFile(
        mode="w", dir=directory(), delete=False
    ) as pending:
        json.dump(state, pending)
    os.replace(pending.name, path)


def recover():
    # A process may have exited between updating the ref and the last
    # registry. Complete the transaction before accepting another write.
    journal = directory() / "pending"
    if not journal.exists():
        return
    pending = json.loads(journal.read_text())
    head = git(pending["repo"], "rev-parse", pending["branch"])
    if head == pending["after"]:
        for thread, state in pending["states"].items():
            save(thread, **state)
    elif head != pending["before"]:
        raise RuntimeError(f"Branch moved during recovery, inspect {journal}")
    journal.unlink()


def remap(state, repo, replacements, head, new_head):
    queue = state["commits"].get(repo, [])
    view = state["branches"].get(repo, {})
    changed = False
    for commits in (queue, view.get("commits", [])):
        for index, revision in enumerate(commits):
            if revision in replacements:
                commits[index] = replacements[revision]
                changed = True
    if view.get("tip") == head and "target" in view:
        # A branch tab follows ancestry, including other sessions.
        view.update(comparison(repo, view["target"], tip=new_head))
        changed = True
    elif "target" in view:
        for key in ("base", "tip"):
            if view[key] in replacements:
                view[key] = replacements[view[key]]
                changed = True
    return changed


def prepare(thread, repo, approved):
    with locked():
        state = load(thread)
        shown = state["branches"].get(repo, {}).get("commits")
        if approved != shown or approved != state["commits"].get(repo):
            raise ValueError("Supply the exact session commits shown")

        states = {path.stem: load(path.stem)
                  for path in directory().glob("*.json")}
        registered = {revision for session in states.values()
                      for revision in session["commits"].get(repo, [])}
        snapshot = checkout(repo)
        new_head, replacements = plan(repo, snapshot, approved, registered)
        if not replacements:
            return approved[-1]

        branch, _, head = snapshot
        updated = {owner: session for owner, session in states.items()
                   if remap(session, repo, replacements, head, new_head)}
        if checkout(repo) != snapshot:
            raise ValueError("Checkout changed during preparation")
        write_json(directory() / "pending", {
            "repo": repo, "branch": branch, "before": head,
            "after": new_head, "states": updated,
        })
        git(repo, "update-ref", "-m", "agents-review prepare", branch,
            new_head, head)
        recover()
        for owner in updated:
            address = socket_path(owner)
            try:
                if running(address):
                    refresh(address)
            except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                print(f"{owner}: retry agents-review show after saving edits. "
                      f"{error}", file=sys.stderr)
        return replacements[approved[-1]]


def comparison(repo, target, tip=None):
    revision = git(repo, "rev-parse", "--verify", "--end-of-options",
                   target + "^{commit}")
    tip = tip or git(repo, "rev-parse", "--verify", "HEAD")
    base = git(repo, "merge-base", revision, tip)
    commits = git(repo, "rev-list", "--reverse", f"{base}..{tip}").splitlines()
    if not commits:
        raise ValueError(f"No commits since {target} in {repo}")
    return {"target": target, "tip": tip, "base": base, "commits": commits}


def record(thread, repo, revision=None, *, paths=None, messages=None):
    with locked():
        state = load(thread)
        queue = state["commits"].setdefault(repo, [])
        if revision is None:
            revision = create_commit(repo, paths, messages)
        else:
            revision = git(repo, "rev-parse", "--verify", "--end-of-options",
                           revision + "^{commit}")
            git(repo, "merge-base", "--is-ancestor", revision, "HEAD")
            for path in directory().glob("*.json"):
                owners = load(path.stem)["commits"]
                if path.stem != thread and revision in owners.get(repo, []):
                    raise ValueError(f"{revision} belongs to another session")
        if revision not in queue:
            if queue and paths is None:
                git(repo, "merge-base", "--is-ancestor", queue[-1], revision)
            queue.append(revision)
        if repo not in state["roots"]:
            state["roots"].append(repo)
        save(thread, **state)
        return revision


def session_view(queue, previous):
    old = [] if "target" in previous else previous.get("commits", [])
    if old == queue:
        return previous
    start = len(old) + 1 if queue[:len(old)] == old else 1
    return {"commits": queue, "start": start}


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
    # Older editors read a different registry and cannot display queues.
    method = "sync_commit_review"
    result = subprocess.run(
        ["nvim", "--server", str(address), "--remote-expr",
         f"luaeval('{method}()')"],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        timeout=10,
    )
    if "attempt to call global 'sync_commit_review'" in result.stdout:
        raise RuntimeError("Save and close the old review, then run show again")
    if result.returncode or result.stdout.strip() != "ok":
        raise RuntimeError(result.stdout)


def launch(thread, roots):
    address = socket_path(thread)
    address.parent.mkdir(mode=0o700, exist_ok=True)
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
    with locked():
        previous = load(thread)
        roots = previous["roots"].copy()
        branches = previous["branches"].copy()
        commits = previous["commits"].copy()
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
            elif not os.getenv("REVIEW_JUMP"):
                for repo, queue in commits.items():
                    branches[repo] = session_view(queue, branches.get(repo, {}))
        elif action == "finish":
            removed = {root(path) for path in paths} if paths else set(roots)
            roots = [repo for repo in roots if repo not in removed]
            for repo in removed:
                branches.pop(repo, None)
                commits.pop(repo, None)
        else:
            raise ValueError(f"Unknown review action: {action}")

        save(thread, roots, branches, commits)
        address = socket_path(thread)
        if running(address):
            try:
                refresh(address)
            except Exception:
                save(thread, **previous)
                raise
        elif action == "show":
            launch(thread, roots)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("add").add_argument("paths", nargs="*")
    commands.add_parser("ask", help="Send a review question from stdin")
    commit = commands.add_parser("commit")
    commit.add_argument("-m", dest="messages", action="append", required=True)
    commit.add_argument("paths", nargs="+")
    commands.add_parser("list", help="List this session's commit IDs")
    register = commands.add_parser("record")
    register.add_argument("revision")
    prepare_command = commands.add_parser(
        "prepare", help="Reorder local commits and print the exact push tip"
    )
    prepare_command.add_argument("approved", nargs="+")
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
    if args.action == "ask":
        from codex_server import connect, RequestError, send_question
        from websocket import WebSocketException

        try:
            if root(".") not in repositories(thread):
                raise ValueError("Review is no longer registered")
            message = sys.stdin.read()
            with connect("agents-review") as server:
                send_question(server, thread, message)
        except (OSError, RequestError, WebSocketException, ValueError) as error:
            sys.exit(str(error))
    elif args.action == "commit":
        revision = record(thread, root("."), paths=args.paths,
                          messages=args.messages)
        print(revision)
    elif args.action == "list":
        with locked():
            for revision in load(thread)["commits"].get(root("."), []):
                print(revision)
    elif args.action == "prepare":
        print(prepare(thread, root("."), args.approved))
    elif args.action == "record":
        print(record(thread, root("."), args.revision))
    elif args.action == "show":
        run(thread, "show", [args.repo] if args.repo else [],
            base=args.base, status=args.status)
    else:
        run(thread, args.action, args.paths)
