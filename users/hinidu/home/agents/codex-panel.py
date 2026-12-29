"""Conky snapshot and XMonad selection for the local Codex daemon."""

from datetime import datetime
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

import agent_schedule
import review

from websocket import WebSocketException, WebSocketTimeoutException

from codex_server import connect, RequestError


def update_questions(questions, entry):
    if entry["type"] == "agentMessage":
        for index, question in enumerate(entry.get("questions") or []):
            question_id = json.dumps(
                ["request_user_input_async", entry["id"], index],
                ensure_ascii=False,
                separators=(",", ":"),
            )
            questions[question_id] = question["title"]
    elif entry["type"] == "userMessage":
        answered = set()
        for part in entry["content"]:
            match = re.fullmatch(r"\s*<send_user_message_question_reply>(.*?)"
                                 r"</send_user_message_question_reply>\s*",
                                 part.get("text", ""), re.DOTALL)
            if match:
                try:
                    replies = json.loads(match[1])
                except ValueError:
                    continue  # Free-form user text may quote the markup.
                if isinstance(replies, list):
                    for reply in replies:
                        if isinstance(reply, dict) and isinstance(
                            reply.get("questionItemId"), str
                        ):
                            answered.add(reply["questionItemId"])
        if answered:
            for question_id in answered:
                questions.pop(question_id, None)
        else:
            # Treat a regular message as moving past the open questions.
            questions.clear()


def final_question(entry):
    if not entry or entry["type"] != "agentMessage":
        return ""
    text = entry["text"].rstrip()
    last_line = text.rsplit("\n", 1)[-1].strip()
    # Older sessions used an explicit marker.
    marked = re.fullmatch(
        r"(?:\*\*)?needs input:(?:\*\*)?\s*(.+)", last_line, re.I
    )
    if marked:
        return marked[1]
    # The last paragraph can explain what will happen after approval.
    # Skip inline code and stop the preview at the last question.
    paragraph = re.split(r"\n[ \t]*\n", text)[-1].strip()
    end = 0
    for match in re.finditer(r"`[^`]*`|(\?[*_]*(?=\s|$))", paragraph):
        if match[1]:
            end = match.end()
    return paragraph[:end]


def last_turn_questions(server, thread, history):
    thread_id = thread["id"]
    cached = history.get(thread_id, {})
    unchanged = (
        "pending" in cached and cached["updated"] == thread["updatedAt"]
    )
    if unchanged and thread["status"]["type"] == "notLoaded":
        return cached["pending"]
    turns = server.call(
        "thread/turns/list",
        threadId=thread_id,
        sortDirection="desc",
        itemsView="summary",
        limit=1,
    )["data"]
    if not turns:
        return ""
    turn = turns[0]
    completed = turn["status"] == "completed"
    if completed:
        if unchanged and cached["turn"] == turn["id"]:
            return cached["pending"]
    elif turn["status"] != "inProgress" or thread["status"]["type"] != "active":
        history.pop(thread_id, None)
        return ""

    last_item = None
    if thread.get("historyMode") == "paginated":
        # Read new items since the last redraw. Revisit the tail as it can
        # still change in place. Keep only the cursor and outstanding questions.
        if cached.get("turn") != turn["id"] or "questions" not in cached:
            cached = {"turn": turn["id"], "questions": {}}
        questions = cached["questions"].copy()
        anchor = cached.get("anchor")
        cursor = {"type": "item", "itemId": anchor} if anchor else None
        entries = server.pages(
            "thread/items/list",
            threadId=thread_id,
            turnId=turn["id"],
            cursor=cursor,
            limit=32,
            sortDirection="asc",
            deferOutput={"commandExecution": True, "mcpToolCall": True},
        )
        for record in entries:
            if last_item is not None:
                update_questions(questions, last_item)
                anchor = last_item["id"]
            last_item = record["item"]
        if not completed:
            history[thread_id] = {
                "turn": turn["id"],
                "questions": questions.copy(),
                "anchor": anchor,
            }
        if last_item is not None:
            update_questions(questions, last_item)
    else:
        questions = {}
        full = server.call(
            "thread/turns/list",
            threadId=thread_id,
            sortDirection="desc",
            itemsView="full",
            limit=1,
        )["data"]
        if not full or full[0]["id"] != turn["id"]:
            return ""
        for last_item in full[0]["items"]:
            update_questions(questions, last_item)

    if not completed:
        return "\n".join(questions.values())

    pending = final_question(last_item)
    history[thread_id] = {
        "turn": turn["id"],
        "updated": thread["updatedAt"],
        "pending": pending,
    }
    return pending


def interval_text(seconds):
    if seconds <= 0 or seconds % 60:
        raise ValueError(f"Invalid schedule interval: {seconds}s")
    if seconds % 86400 == 0:
        return "день" if seconds == 86400 else f"{seconds // 86400} д"
    hours, minutes = divmod(seconds // 60, 60)
    if not minutes:
        return "час" if hours == 1 else f"{hours} ч"
    if not hours:
        return "минуту" if minutes == 1 else f"{minutes} мин"
    return f"{hours} ч {minutes} мин"


def scheduled_waits():
    now = time.time()
    today = datetime.fromtimestamp(now).date()
    waits = {}
    for task in agent_schedule.pending():
        due = datetime.fromtimestamp(task["due"])
        days = (due.date() - today).days
        if days == 0:
            when = due.strftime("%H:%M")
        elif days == 1:
            when = due.strftime("Завтра в %H:%M")
        else:
            when = due.strftime("%d.%m %H:%M")
        if task["due"] <= now:
            when += " · ждёт отправки"
        elif task["period"]:
            when += " · раз в " + interval_text(task["period"])
        elif days == 0:
            minutes = math.ceil((task["due"] - now) / 60)
            when += " · через " + interval_text(minutes * 60)
        waits.setdefault(task["thread"], []).append(when + "\n" + task["title"])
    return waits


def session_list(server, history):
    waits = scheduled_waits()
    loaded = set(server.pages("thread/loaded/list"))
    threads = {
        thread["id"]: thread
        for thread in server.pages(
            "thread/list", archived=False, sortKey="updated_at", limit=32
        )
    }

    for thread_id in history.keys() - threads.keys():
        del history[thread_id]
    sessions = []
    replay = set()
    for thread_id, thread in threads.items():
        status = thread["status"]["type"]
        flags = thread["status"].get("activeFlags", [])
        commands = []
        question = ""
        warning = ""
        state = {
            "active": "working",
            "idle": "done",
            "notLoaded": "done",
        }.get(status, status)
        try:
            if thread_id in loaded:
                commands = [
                    terminal["command"]
                    for terminal in server.pages(
                        "thread/backgroundTerminals/list", threadId=thread_id
                    )
                ]
            if flags:
                state = "blocked"
                question = (
                    "Требуется подтверждение"
                    if "waitingOnApproval" in flags
                    else "Ожидает ответа"
                )
                # Attaching to a waiting thread replays pending requests.
                # Only the user answers them.
                server.call(
                    "thread/resume", threadId=thread_id, excludeTurns=True
                )
                replay.add(thread_id)
            else:
                question = last_turn_questions(server, thread, history)
                if question and state == "done":
                    state = "blocked"
        except RequestError as error:
            history.pop(thread_id, None)
            print(error, file=sys.stderr)
            if not question:
                warning = "Детали сессии недоступны"
        reminders = waits.get(thread_id, [])
        if state == "done" and (commands or reminders):
            state = "scheduled"
        name = (
            thread.get("name") or thread["preview"].strip()[:100] or thread_id
        )
        sessions.append(dict(
            id=thread_id,
            cwd=thread["cwd"],
            name=name,
            since=thread["updatedAt"],
            state=state,
            needs=question,
            warning=warning,
            commands=commands,
            reminders=reminders,
        ))

    # Allow time for replays that did not arrive during the other RPCs.
    deadline = time.monotonic() + 0.25
    while replay - {thread_id for thread_id, _ in server.pending.values()}:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        server.connection.settimeout(remaining)
        try:
            server.receive()
        except WebSocketTimeoutException:
            break
    for session in sessions:
        previews = [
            preview for thread_id, preview in server.pending.values()
            if thread_id == session["id"]
        ]
        if previews and session["id"] in replay:
            session["needs"] = "\n".join(previews)
    priority = {"blocked": 0, "working": 1, "scheduled": 1, "done": 2}

    def session_order(session):
        thread_id = session["id"]
        state = session["state"]
        # Progress updates must not move the number used to focus a session.
        if state in ("working", "scheduled"):
            return priority[state], threads[thread_id]["createdAt"], thread_id
        return priority.get(state, 1), -session["since"], thread_id

    sessions.sort(key=session_order)
    return sessions, loaded


def xdotool(*args):
    return subprocess.run(
        ["xdotool", *args], capture_output=True, text=True
    ).stdout.strip()


def title_matches(title, thread_id, ambiguous):
    # Codex 0.177.1 shows the first 29 ID characters followed by "...".
    prefix = thread_id[:29]
    title = re.sub(r"^(?:● )?\[ [!.] \] Action Required \| ", "", title)
    first_part = title.split(" ", 1)[0]
    return first_part == thread_id or (
        prefix not in ambiguous and first_part == prefix + "..."
    )


def focused_thread(sessions, ambiguous):
    window = xdotool("getwindowfocus")
    if not window:
        return None, False
    kind = xdotool("getwindowclassname", window)
    title = xdotool("getwindowname", window)
    if kind == "AgentReview" and title.startswith("Review "):
        return title.removeprefix("Review "), True
    if kind == "kitty":
        identifiers = {session["id"] for session in sessions}
        identifiers.update(
            path.stem for path in review.directory().glob("*.json")
        )
        matches = [
            thread for thread in identifiers
            if title_matches(title, thread, ambiguous)
        ]
        if len(matches) == 1:
            return matches[0], False
    return None, False


def finish_archived(server, sessions):
    # A session can fall off the panel or go idle without being archived.
    registered = {path.stem for path in review.directory().glob("*.json")}
    missing = registered - {session["id"] for session in sessions}
    if not missing:
        return
    for thread in server.pages(
        "thread/list", archived=True, includedThreadIds=sorted(missing)
    ):
        if thread["id"] in missing:
            try:
                review.run(thread["id"], "finish", [])
            except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                print(error, file=sys.stderr)


def annotate_reviews(sessions, focused):
    owners = {}
    numbers = {
        session["id"]: number for number, session in enumerate(sessions[:9], 1)
    }
    registered = {
        path.stem: review.load(path.stem)
        for path in review.directory().glob("*.json")
    }
    for thread, state in registered.items():
        for root in state["roots"]:
            owners.setdefault(root, []).append(thread)
    for session in sessions:
        thread = session["id"]
        session["focused"] = thread == focused
        session["reviews"] = []
        if thread not in registered:
            continue
        state = registered[thread]
        for root in state["roots"]:
            others = [
                f"#{numbers[owner]}" if owner in numbers else "…"
                for owner in owners[root] if owner != thread
            ]
            session["reviews"].append({
                "name": Path(root).name,
                "others": others,
                "count": len(state["commits"].get(root, [])),
                "open": review.socket_path(thread).exists(),
            })


def load_snapshot():
    try:
        return json.loads(snapshot_path.read_text())
    except FileNotFoundError:
        return {"sessions": [], "rows": [], "ambiguous": []}


def render(filters, *format_args):
    snapshot = {"sessions": [], "rows": [], "ambiguous": []}
    # A new Nix store path means cached answers may need reclassification.
    previous = load_snapshot()
    history = (
        previous["history"] if previous.get("renderer") == __file__ else {}
    )
    try:
        with connect("conky") as server:
            sessions, loaded = session_list(server, history)
            try:
                finish_archived(server, sessions)
            except RequestError as error:
                print(error, file=sys.stderr)
    except (OSError, WebSocketException, RequestError) as error:
        print(error, file=sys.stderr)
        output = "Codex · сервер недоступен"
    else:
        snapshot["renderer"] = __file__
        snapshot["history"] = history
        identifiers = loaded | {session["id"] for session in sessions}
        prefixes = set()
        for thread_id in identifiers:
            prefix = thread_id[:29]
            if prefix in prefixes:
                snapshot["ambiguous"].append(prefix)
            prefixes.add(prefix)
        focused, _ = focused_thread(sessions, snapshot["ambiguous"])
        annotate_reviews(sessions, focused)
        for session in sessions:
            snapshot["sessions"].append({
                "id": session["id"], "cwd": session["cwd"]
            })
        rendered = subprocess.run(
            ["jq", "-r", "-L", filters, *format_args,
             "-f", str(Path(filters) / "panel.jq")],
            input=json.dumps({"sessions": sessions}),
            text=True,
            capture_output=True,
        )
        if rendered.returncode:
            raise RuntimeError(rendered.stderr)
        lines = []
        for line in rendered.stdout.rstrip("\n").split("\n"):
            number, text = line.split("\t", 1)
            snapshot["rows"].append(
                sessions[int(number) - 1]["id"] if number else None
            )
            lines.append(text)
        output = "\n".join(lines)
    with tempfile.NamedTemporaryFile(
        mode="w", dir=snapshot_path.parent, delete=False
    ) as pending:
        json.dump(snapshot, pending)
    os.replace(pending.name, snapshot_path)
    print(output)


def focus_review(session):
    thread = session["id"]
    for window in xdotool("search", "--class", "^AgentReview$").splitlines():
        if xdotool("getwindowname", window) == f"Review {thread}":
            print("window", window)
            return
    cwd = Path(session["cwd"])
    if not review.repositories(thread):
        try:
            review.root(cwd)
        except subprocess.CalledProcessError:
            subprocess.run(["notify-send", "Codex", "Пока нечего показывать"])
            return
    # XMonad waits for this helper. Let it manage Kitty while Neovim starts.
    subprocess.Popen(
        ["agents-review", "show"], cwd=cwd,
        env=dict(os.environ, CODEX_THREAD_ID=thread, REVIEW_JUMP="1"),
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL, start_new_session=True,
    )
    print("workspace diff")


def focus(snapshot, projects_file, target):
    sessions = snapshot["sessions"]
    show_review = target.startswith("review-")
    if show_review:
        target = target.removeprefix("review-")
        if target == "d":
            target, in_review = focused_thread(sessions, snapshot["ambiguous"])
            show_review = not in_review
    if target in tuple("123456789"):
        selected = sessions[int(target) - 1:int(target)]
    else:
        selected = [session for session in sessions if session["id"] == target]
    if not selected and target and re.fullmatch(r"[a-zA-Z0-9-]+", target):
        # A running review may outlive its numbered slot on the panel.
        roots = review.repositories(target)
        if roots:
            selected = [{"id": target, "cwd": roots[0]}]
    if not selected:
        subprocess.run([
            "notify-send", "--expire-time=4000", "Codex",
            "Сессия отсутствует на панели",
        ])
        return
    session = selected[0]
    if show_review:
        focus_review(session)
        return
    for window in xdotool("search", "--class", "^kitty$").splitlines():
        if title_matches(
            xdotool("getwindowname", window),
            session["id"],
            snapshot["ambiguous"],
        ):
            print("window", window)
            return
    cwd = Path(session["cwd"])
    matches = []
    for project in json.loads(Path(projects_file).read_text()):
        for directory in project["agentDirectories"]:
            path = Path(directory).expanduser()
            if cwd.is_relative_to(path):
                matches.append((len(path.parts), project["name"]))
    workspace = max(matches)[1] if matches else None
    options = ["--name", "workspace-" + workspace] if workspace else []
    subprocess.Popen(
        ["kitty", *options, "--directory", str(cwd),
         "codex", "resume", session["id"]],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    if workspace:
        print("workspace", workspace)


if __name__ == "__main__":
    snapshot_path = Path(os.environ["XDG_RUNTIME_DIR"]) / "codex-panel.json"
    operation, *arguments = sys.argv[1:]
    if operation == "render":
        render(*arguments)
    else:
        snapshot = load_snapshot()
        if operation == "focus":
            focus(snapshot, *arguments)
        elif operation == "row":
            row = int(arguments[0])
            if 1 <= row <= len(snapshot["rows"]) and snapshot["rows"][row - 1]:
                print(snapshot["rows"][row - 1])
        else:
            raise ValueError(f"Unknown panel operation: {operation}")
