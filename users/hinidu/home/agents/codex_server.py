"""Local Codex app-server protocol shared by Conky and Neovim."""

from contextlib import contextmanager
import json
import os
from pathlib import Path
import socket

from websocket import create_connection


class RequestError(RuntimeError):
    pass


class AppServer:
    def __init__(self, connection, name):
        self.connection = connection
        self.request_id = 0
        self.pending = {}
        self.call("initialize", clientInfo={"name": name, "version": "1"},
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


@contextmanager
def connect(name):
    codex_home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
    control = codex_home / "app-server-control/app-server-control.sock"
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
            yield AppServer(connection, name)
        finally:
            connection.close(timeout=0)


def send_question(server, thread, message):
    if not message.strip():
        raise ValueError("Empty review question")
    session = server.call("thread/read", threadId=thread)["thread"]
    if session["id"] != thread:
        raise ValueError("Unexpected Codex thread")
    status = session["status"]
    content = [{"type": "text", "text": message}]
    if status["type"] == "idle":
        server.call("turn/start", threadId=thread, input=content)
        return
    if status["type"] != "active":
        raise ValueError("Open the Codex session first")
    if status["activeFlags"]:
        raise ValueError("Resolve the pending request in Codex first")
    turns = server.call("thread/turns/list", threadId=thread, limit=1,
                        itemsView="summary", sortDirection="desc")["data"]
    if not turns or turns[0]["status"] != "inProgress":
        raise ValueError("Codex turn changed, try again")
    server.call("turn/steer", threadId=thread, expectedTurnId=turns[0]["id"],
                input=content)
