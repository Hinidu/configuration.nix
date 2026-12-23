"""Conky snapshot and XMonad selection for the local Codex daemon."""

import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
import time

from websocket import (
    create_connection,
    WebSocketException,
    WebSocketTimeoutException,
)


class RequestError(RuntimeError):
    pass


class AppServer:
    def __init__(self, connection):
        self.connection = connection
        self.request_id = 0
        self.pending = {}
        self.call("initialize", clientInfo={"name": "conky", "version": "1"},
                  capabilities={"experimentalApi": True})
        self.connection.send(json.dumps({"method": "initialized"}))

    def receive(self):
        message = json.loads(self.connection.recv())
        method = message.get("method", "")
        params = message.get("params", {})
        if method == "serverRequest/resolved":
            self.pending.pop(params["requestId"], None)
        elif "id" in message and method:
            if method == "item/tool/requestUserInput":
                preview = "\n".join(
                    question["question"] for question in params["questions"]
                )
            elif method.endswith("/requestApproval"):
                preview = params.get("reason") or params.get("command")
            elif method == "mcpServer/elicitation/request":
                preview = params.get("message")
            else:
                preview = None
            if preview:
                self.pending[message["id"]] = (params["threadId"], preview)
        return message

    def call(self, method, **params):
        self.request_id += 1
        self.connection.send(json.dumps({
            "id": self.request_id,
            "method": method,
            "params": params,
        }))
        while True:
            message = self.receive()
            if "method" not in message and message.get("id") == self.request_id:
                if "error" in message:
                    raise RequestError(
                        f"{method}: {message['error']['message']}"
                    )
                return message["result"]

    def pages(self, method, **params):
        while True:
            page = self.call(method, **params)
            yield from page["data"]
            if not page.get("nextCursor"):
                return
            params["cursor"] = page["nextCursor"]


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


def session_list(server, history):
    loaded = set(server.pages("thread/loaded/list"))
    threads = {}
    cutoff = time.time() - 4 * 86400
    for thread in server.pages("thread/list", sortKey="updated_at", limit=32):
        if thread["updatedAt"] < cutoff:
            break
        threads[thread["id"]] = thread
    # Old live sessions can still have a running terminal or a pending question.
    missing = list(loaded - threads.keys())
    for start in range(0, len(missing), 100):
        for thread in server.pages(
            "thread/list", includedThreadIds=missing[start:start + 100]
        ):
            threads[thread["id"]] = thread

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
                elif commands and state == "done":
                    state = "scheduled"
        except RequestError as error:
            history.pop(thread_id, None)
            print(error, file=sys.stderr)
            if not question:
                warning = "Детали сессии недоступны"
        if state == "done" and thread["updatedAt"] < cutoff:
            continue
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
    sessions.sort(key=lambda session: (
        priority.get(session["state"], 1), -session["since"], session["id"]
    ))
    return sessions[:9], loaded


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


def load_snapshot():
    try:
        return json.loads(snapshot_path.read_text())
    except FileNotFoundError:
        return {"sessions": [], "rows": []}


def render(filters, *format_args):
    codex_home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
    control = codex_home / "app-server-control/app-server-control.sock"
    snapshot = {"sessions": [], "rows": [], "ambiguous": []}
    # A new Nix store path means cached answers may need reclassification.
    previous = load_snapshot()
    history = (
        previous["history"] if previous.get("renderer") == __file__ else {}
    )
    try:
        with socket.socket(socket.AF_UNIX) as transport:
            transport.settimeout(3)
            transport.connect(str(control))
            connection = create_connection(
                "ws://localhost/",
                socket=transport,
                timeout=3,
                suppress_origin=True,
            )
            try:
                sessions, loaded = session_list(AppServer(connection), history)
            finally:
                connection.close(timeout=0)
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
        window = xdotool("getwindowfocus")
        title = (
            xdotool("getwindowname", window)
            if window and xdotool("getwindowclassname", window) == "kitty"
            else ""
        )
        for session in sessions:
            session["focused"] = title_matches(
                title, session["id"], snapshot["ambiguous"]
            )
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


def focus(snapshot, projects_file, target):
    sessions = snapshot["sessions"]
    if target in tuple("123456789"):
        selected = sessions[int(target) - 1:int(target)]
    else:
        selected = [session for session in sessions if session["id"] == target]
    if not selected:
        subprocess.run([
            "notify-send", "--expire-time=4000", "Codex",
            "Сессия отсутствует на панели",
        ])
        return
    session = selected[0]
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
