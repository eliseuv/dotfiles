"""Single-purpose socket between svcctl and the host's primary user."""

import json
import os
from pathlib import Path
import re
import secrets
import socket
import subprocess
import sys
import time

SOCKET = "/run/dashboard-sessions.sock"
SESSION = re.compile(r"(codex|claude) ([a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})")
TICKET = re.compile(r"[a-f0-9]{64}")
TTL = 45


def request(command):
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(18)
        client.connect(SOCKET)
        client.sendall((command + "\n").encode())
        with client.makefile() as stream:
            return json.loads(stream.readline())


def prepare(directory, selection):
    if not SESSION.fullmatch(selection):
        raise ValueError("Invalid session")
    directory.mkdir(mode=0o700, exist_ok=True)
    for old in directory.iterdir():
        try:
            if TICKET.fullmatch(old.name) and time.time() - old.stat().st_mtime > TTL:
                old.unlink(missing_ok=True)
        except FileNotFoundError:
            pass
    ticket = secrets.token_hex(32)
    with (directory / ticket).open("x") as stream:
        stream.write(selection)
    return {"ticket": ticket}


def consume(directory, ticket):
    if not TICKET.fullmatch(ticket):
        raise ValueError("Invalid ticket")
    path = directory / ticket
    with path.open() as stream:
        # Only one competing opener can unlink this file successfully.
        path.unlink()
        if not 0 <= time.time() - os.fstat(stream.fileno()).st_mtime <= TTL:
            raise ValueError("Expired ticket")
        selection = SESSION.fullmatch(stream.read())
        if not selection:
            raise ValueError("Invalid session")
        return selection.groups()


def serve(directory, command):
    if command == "sessions":
        result = subprocess.run(
            ["ai-resume", "--json"], capture_output=True, timeout=15, check=True,
            stdin=subprocess.DEVNULL,
        )
        return json.loads(result.stdout)
    if command.startswith("session-ticket "):
        return prepare(directory, command.removeprefix("session-ticket "))
    raise ValueError("Invalid session request")


if __name__ == "__main__":
    if sys.argv[1] == "launch":
        try:
            tool, session_id = consume(Path(os.environ["XDG_RUNTIME_DIR"]) / "dashboard-sessions", sys.argv[2])
        except (ValueError, OSError):
            sys.exit("Invalid or expired ticket. Reopen the session from the dashboard.")
        os.execlp("ai-resume", "ai-resume", "--session", tool, session_id)
    try:
        if sys.argv[1] == "serve":
            body = serve(Path(os.environ["XDG_RUNTIME_DIR"]) / "dashboard-sessions",
                         sys.stdin.readline(128).rstrip("\n"))
        else:
            body = request(sys.argv[1])
    except (ValueError, OSError, subprocess.SubprocessError):
        body = {"error": "Session helper unavailable. Check ai-resume and the host services."}
    print(json.dumps(body))
