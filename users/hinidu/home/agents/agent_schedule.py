"""Durable reminders for local Codex threads, shared with the Conky panel."""

import argparse
from contextlib import closing
from datetime import datetime
import math
import os
from pathlib import Path
import re
import sqlite3
import sys
import time

from websocket import WebSocketException

from codex_server import connect, RequestError


def database():
    home = os.getenv("XDG_STATE_HOME") or Path.home() / ".local/state"
    return Path(home) / "agents-schedule" / "tasks.sqlite3"


def pending():
    path = database()
    if not path.exists():
        return []
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        return db.execute("""
            SELECT id, thread, due, period, title FROM tasks ORDER BY due, id
        """).fetchall()


def add(thread, due, period, title, prompt):
    path = database()
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with closing(sqlite3.connect(path)) as db, db:
        db.execute("""
            CREATE TABLE IF NOT EXISTS tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                thread TEXT NOT NULL,
                due INTEGER NOT NULL,
                period INTEGER CHECK (period > 0),
                title TEXT NOT NULL,
                prompt TEXT NOT NULL
            )
        """)
        return db.execute("""
            INSERT INTO tasks(thread, due, period, title, prompt)
            VALUES (?, ?, ?, ?, ?)
        """, (thread, due, period, title, prompt)).lastrowid


def cancel(thread, task_id):
    if database().exists():
        with closing(sqlite3.connect(database())) as db, db:
            deleted = db.execute("""
                DELETE FROM tasks WHERE id = ? AND (? IS NULL OR thread = ?)
            """, (task_id, thread, thread))
            if deleted.rowcount:
                return
    raise ValueError(f"No pending task #{task_id} in this scope")


def deliver(server, task):
    thread = task["thread"]
    sessions = server.pages("thread/list", archived=False,
                            includedThreadIds=[thread])
    session = next((entry for entry in sessions if entry["id"] == thread), None)
    if not session:
        raise RequestError(f"Thread {thread} is archived or unavailable")
    if session["status"]["type"] == "notLoaded":
        # Resolve failures before submitting anything to the durable queue.
        session = server.call("thread/resume", threadId=thread,
                              excludeTurns=True)["thread"]
    status = session["status"]
    if session["id"] != thread or status["type"] not in ("idle", "active"):
        raise RequestError(f"Could not load thread {thread}")
    if status.get("activeFlags"):
        return False

    # The daemon may have accepted the prompt just before a lost reply or
    # shutdown. Check both the queue and recently dispatched user turns.
    prefix = f"agents-schedule-{task['id']}-"
    client_id = prefix + str(task["due"])
    for queued in server.pages("thread/queue/list", threadId=thread):
        previous = queued["clientUserMessageId"]
        if previous.startswith(prefix):
            # Avoid accumulating reminders behind a long-running turn.
            return previous == client_id
    turns = server.call("thread/turns/list", threadId=thread, limit=5,
                        sortDirection="desc", itemsView="summary")["data"]
    if any(entry.get("clientId") == client_id
           for turn in turns for entry in turn["items"]
           if entry["type"] == "userMessage"):
        return True

    message = (f"[agents-schedule #{task['id']}, automatic follow-up. "
               f"No new user approval.]\n{task['prompt']}")
    response = server.call(
        "thread/queue/add", threadId=thread, clientUserMessageId=client_id,
        input=[{"type": "text", "text": message}],
    )
    if response["queuedSubmission"]["clientUserMessageId"] != client_id:
        raise RequestError("Unexpected queued message ID")
    return True


def dispatch(now):
    for task in pending():
        if task["due"] > now:
            break
        # Serialize cancellation and concurrent ticks, committing each
        # successful delivery independently. Conky can still read the DB.
        with closing(sqlite3.connect(database())) as db, db:
            db.execute("BEGIN IMMEDIATE")
            row = db.execute("""
                SELECT prompt FROM tasks WHERE id = ? AND due = ?
            """, (task["id"], task["due"])).fetchone()
            if not row:
                continue
            try:
                with connect("agents-schedule") as server:
                    if not deliver(server, dict(task, prompt=row[0])):
                        continue
            except (OSError, WebSocketException, RequestError) as error:
                print(f"Task #{task['id']} will retry: {error}",
                      file=sys.stderr)
                continue
            period = task["period"]
            if period:
                # Coalesce missed ticks and keep the original phase.
                missed = (now - task["due"]) // period
                due = task["due"] + (missed + 1) * period
                db.execute("UPDATE tasks SET due = ? WHERE id = ?",
                           (due, task["id"]))
            else:
                db.execute("DELETE FROM tasks WHERE id = ?", (task["id"],))


def duration(value):
    match = re.fullmatch(r"([1-9][0-9]*)([mhd])", value)
    if not match:
        raise argparse.ArgumentTypeError("Expected e.g. 15m, 2h or 1d")
    return int(match[1]) * {"m": 60, "h": 3600, "d": 86400}[match[2]]


def start_time(options):
    now = time.time()
    if options.at is not None:
        start = datetime.strptime(options.at, "%Y-%m-%d %H:%M").timestamp()
        if start <= now:
            raise ValueError("The first run must be in the future")
        return int(start)
    delay = options.delay or options.every
    if not delay:
        raise ValueError("Specify --at, --in or --every")
    # The calendar timer ticks on minute boundaries. Never fire early.
    return math.ceil((now + delay) / 60) * 60


def main():
    parser = argparse.ArgumentParser(prog="agents-schedule")
    commands = parser.add_subparsers(dest="action", required=True)
    create = commands.add_parser("add", help="schedule in this Codex thread")
    first = create.add_mutually_exclusive_group()
    first.add_argument("--at", metavar="YYYY-MM-DD HH:MM", help="local time")
    first.add_argument("--in", dest="delay", type=duration, metavar="15m")
    create.add_argument("--every", type=duration, metavar="1h",
                        help="repeat interval, also the default initial delay")
    create.add_argument("--title", required=True, help="short Conky label")
    create.add_argument("prompt")
    commands.add_parser("list", help="show pending tasks")
    commands.add_parser("dispatch", help="deliver due tasks (systemd timer)")
    remove = commands.add_parser("cancel", help="cancel a pending task")
    remove.add_argument("id", type=int)
    options = parser.parse_args()
    thread = os.getenv("CODEX_THREAD_ID")
    try:
        if options.action == "dispatch":
            dispatch(int(time.time()))
        elif options.action == "list":
            for task in pending():
                if thread and task["thread"] != thread:
                    continue
                repeat = (f" every {task['period'] // 60}m"
                          if task["period"] else "")
                when = datetime.fromtimestamp(task["due"])
                print(f"#{task['id']} {when:%Y-%m-%d %H:%M}{repeat} "
                      f"{task['thread']} {task['title']}")
        elif options.action == "cancel":
            cancel(thread, options.id)
        else:
            if not thread:
                raise ValueError("Schedule from a Codex session")
            title = " ".join(options.title.split())
            if not title or not options.prompt.strip():
                raise ValueError("Both title and prompt must be nonempty")
            due = start_time(options)
            when = datetime.fromtimestamp(due)
            task_id = add(thread, due, options.every, title, options.prompt)
            print(f"#{task_id} {when:%Y-%m-%d %H:%M} {title}")
    except (ValueError, OverflowError, OSError, sqlite3.Error) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
