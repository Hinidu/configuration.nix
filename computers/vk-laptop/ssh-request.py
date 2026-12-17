"""Describe a likely SSH key use. Only ssh-agent knows what it will sign."""

import getopt
import json
import os
import re
import socket
import struct
import subprocess
import sys
from pathlib import Path


WRAPPERS = {"bash", "sh", "fish", "zsh", "env", "timeout", "bwrap", "setsid"}


def agent_clients():
    # OpenSSH 10.6 leaves the agent's sockets open across exec of askpass.
    # SO_PEERCRED names the original connector, even if it passed the fd on.
    # Count connections, including ones whose process has already exited.
    runtime = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    for descriptor in Path("/proc/self/fd").iterdir():
        if int(descriptor.name) < 3 or not descriptor.is_socket():
            continue
        with socket.socket(fileno=int(descriptor.name)) as connection:
            if connection.getsockname() != f"{runtime}/ssh-agent":
                continue
            if connection.getsockopt(socket.SOL_SOCKET, socket.SO_ACCEPTCONN):
                continue
            credentials = connection.getsockopt(
                socket.SOL_SOCKET, socket.SO_PEERCRED, 12
            )
            pid, uid, _ = struct.unpack("3i", credentials)
            yield pid if uid == os.getuid() else 0


def file_id(path):
    # Git also runs via a hard link in libexec/git-core.
    metadata = path.stat()
    return metadata.st_dev, metadata.st_ino


def arguments(process):
    # Never show a raw command line. It may include secrets, markup or
    # control characters. Only display fields matching a narrow grammar.
    return os.fsdecode((process / "cmdline").read_bytes()).split("\0")[1:-1]


def git_action(process):
    remaining = iter(arguments(process))
    for argument in remaining:
        if argument in ("-c", "-C"):
            next(remaining, None)
        elif not argument.startswith("-"):
            return argument
    return None


def origin(process, programs):
    releases = Path.home() / ".codex/packages/app-server-daemon/releases"
    action = None
    for _ in range(20):
        status = (process / "status").read_bytes()
        parent = int(status.split(b"\nPPid:")[1].split()[0])
        if parent <= 1:
            break
        process = Path(f"/proc/{parent}")
        try:
            executable = process / "exe"
            program = programs.get(file_id(executable))
            path = executable.readlink()
        except OSError:
            # Keep the action even if an ancestor exited or hides its exe.
            break
        if program == "git":
            # git pull launches git fetch.
            command = git_action(process)
            if not action or (action == "fetch" and command == "pull"):
                action = command
        elif program in ("Codex", "Zed", "kitty"):
            return action, program
        elif path.name in ("codex", "codex-exec-server") and (
            path.match(releases / "*/bin/*")
        ):
            # The daemon runs its own user-writable copy.
            return action, "Codex?"
        elif program != "git-lfs" and not (
            path.is_relative_to("/nix/store") and path.name in WRAPPERS
        ):
            return action, process_name(path)
    return action, "источник неясен"


def process_name(executable):
    if re.fullmatch(r"[\w.+-]{1,32}", executable.name, re.ASCII):
        return f"«{executable.name}»"
    return "неизвестный процесс"


def ssh_target(destination, flags):
    target = f"В команде ssh — {destination}"
    for flag, value in flags:
        if flag == "-o":
            option = re.match(
                r"\s*(hostname|proxycommand|proxyjump|forwardagent)\b",
                value, re.ASCII | re.I,
            )
            if option:
                return f"{target}\n⚠ Параметр ssh -o {option[1]}"
        if flag in ("-F", "-A", "-J", "-W", "-L", "-R", "-D"):
            return f"{target}\n⚠ Параметр ssh {flag}"
    return target


def ssh_request(process, action):
    # Parse options without running ssh -G, which can execute Match exec.
    options = (
        "46AaCfGgKkMNnqsTtVvXxYyZ"
        "B:b:c:D:E:e:F:I:i:J:L:l:m:O:o:P:p:R:S:W:w:"
    )
    try:
        flags, positional = getopt.getopt(arguments(process), options)
    except getopt.GetoptError:
        positional = []
    if not positional or not re.fullmatch(
        r"[\w.@:\[\]-]{1,120}", positional[0], re.ASCII
    ):
        return "⚠ ssh", "Адрес не распознан"

    target = ssh_target(positional[0], flags)
    if len(positional) == 1:
        return "ssh", target

    command = " ".join(positional[1:])
    remote = re.fullmatch(
        r"(git-upload-pack|git-receive-pack) '([\w./+-]{1,160})'",
        command, re.ASCII,
    )
    if remote:
        service, repository = remote.groups()
        target += f"\n{repository}"
        if service == "git-receive-pack" and action == "push":
            return "git push", target
        if service == "git-upload-pack" and action in (
            "clone", "fetch", "pull", "ls-remote"
        ):
            return f"git {action}", target
        return service, target
    lfs = re.fullmatch(
        r"git-lfs-(?:authenticate|transfer) "
        r"([\w./+-]{1,160}) (upload|download)",
        command, re.ASCII,
    )
    if lfs:
        return f"Git LFS · {lfs[2]}", f"{target}\n{lfs[1]}"
    return "ssh · удалённая команда", target


def describe(programs):
    clients = list(agent_clients())
    if len(clients) > 1:
        return "⚠ SSH · несколько клиентов", "Кто запросил подпись, неясно"
    if not clients or clients[0] <= 1:
        return "⚠ SSH · клиент неизвестен", "Нет данных о соединении"

    pid = clients[0]
    process = Path(f"/proc/{pid}")
    executable = process / "exe"
    client = programs.get(file_id(executable))
    if client not in ("ssh", "ssh-keygen"):
        return "⚠ SSH · неизвестный клиент", (
            f"{process_name(executable.readlink())} · PID {pid}"
        )
    action, initiator = origin(process, programs)
    if client == "ssh-keygen":
        return f"ssh-keygen · {initiator}", f"Подпись данных · PID {pid}"
    operation, target = ssh_request(process, action)
    return f"{operation} · {initiator}", target


def notify(programs, prompt):
    try:
        title, details = describe(programs)
    except OSError:
        # A process may exit or deny access to its /proc entries.
        title, details = "⚠ SSH · клиент неизвестен", "Процесс недоступен"

    fingerprint = re.fullmatch(
        r"Allow use of key [^\n]*\?\n"
        r"Key fingerprint SHA256:([a-zA-Z0-9+/]{43})\."
        r'(?:\npublic key authentication request for user "[\w.-]+"'
        r' to listed host)?',
        prompt, re.ASCII,
    )
    if not fingerprint:
        details += "\n⚠ Не удалось распознать запрос агента"
    elif title.startswith("⚠"):
        details += f"\nКлюч SHA256:{fingerprint[1]}"
    else:
        details += f"\nКлюч {fingerprint[1][:12]}…"

    subprocess.run([
        "notify-send", "--print-id", "--urgency=critical",
        "--app-name=ssh-agent", "--", title,
        f"{details}\nПриложите палец к сканеру",
    ], check=True)


if __name__ == "__main__":
    paths = json.loads(sys.argv[1])
    programs = {
        file_id(Path(path)): name for name, path in paths.items()
        if Path(path).is_file()
    }
    notify(programs, sys.argv[2])
