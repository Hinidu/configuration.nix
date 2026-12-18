"""Check server releases without launching MCP or unlocking the vault."""

import json
import re
import subprocess
import sys
from http.client import HTTPException
from pathlib import Path
from urllib.request import urlopen


CATALOG = (
    "https://nexus.vkteam.ru/repository/raw-rustore-ai-launcher/"
    "mcp-setup-dialog/catalog.json"
)
PYPI = "https://pypi.org/pypi/ytsaurus-mcp/json"
VK_CALLS = "@mcp-servers/vk-calls"
VK_CALLS_REGISTRY = (
    "https://nexus.vkteam.ru/repository/npm-rustore-mcp-servers/"
    "@mcp-servers%2fvk-calls"
)


def fetch(url):
    with urlopen(url, timeout=15) as response:
        return json.load(response)


def version(release):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", release):
        raise ValueError(f"Unexpected MCP version: {release!r}")
    return tuple(map(int, release.split(".")))


def check(package_path, wheels_path):
    packages = json.loads(Path(package_path).read_text())["dependencies"]
    wheels = json.loads(Path(wheels_path).read_text())
    updates = []
    failures = []

    def compare(name, pinned, latest):
        if version(latest) > version(pinned):
            updates.append(f"{name}: {pinned} → {latest}")

    # RuStore publishes VK Calls separately from the launcher catalog.
    calls_version = packages.pop(VK_CALLS)
    try:
        latest = fetch(VK_CALLS_REGISTRY)["dist-tags"]["latest"]
        compare(VK_CALLS, calls_version, latest)
    except (OSError, HTTPException, KeyError, TypeError, ValueError) as error:
        failures.append(f"VK Calls: {error}")

    try:
        catalog = fetch(CATALOG)["packages"]
        for package, pinned in packages.items():
            compare(package, pinned, catalog[package]["npm_version"])
    except (OSError, HTTPException, KeyError, TypeError, ValueError) as error:
        failures.append(f"Nexus: {error}")

    try:
        compare("ytsaurus-mcp", wheels["ytsaurus-mcp"]["version"],
                fetch(PYPI)["info"]["version"])
    except (OSError, HTTPException, KeyError, TypeError, ValueError) as error:
        failures.append(f"PyPI: {error}")

    if updates:
        message = "\n".join(updates)
        print(message)
        subprocess.run(["notify-send", "Доступны обновления MCP", message],
                       check=True)
    if failures:
        for failure in failures:
            print(failure, file=sys.stderr)
        subprocess.run(["notify-send", "Проверка MCP не завершена",
                        "Подробности в журнале check-mcp-updates"], check=True)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(check(*sys.argv[1:]))
