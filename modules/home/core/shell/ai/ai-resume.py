"""Fuzzy-pick a Claude Code or Codex session and continue it.

Sources:
  - Claude transcripts under ~/.claude/projects/*/*.jsonl; a transcript
    whose first entrypoint is `sdk-cli` was spawned by `claude remote-control`
  - Running Claude sessions from `claude agents --json` and ~/.claude/sessions; a process in the
    claude-remote-control.service cgroup is a Remote Control (app) session
  - Codex threads from `codex app-server` (stdio JSON-RPC `thread/list`);
    an originator ending in `_remote` marks a thread started from the app

None of these formats is a stable API, so every parser tolerates missing
fields and a failing source only costs its own rows.
"""

import argparse
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

CLAUDE_REMOTE_UNIT = "claude-remote-control.service"
CODEX_REMOTE_SOCKET = (
    Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))
    / "codex-remote-control/app-server.sock"
)
CODEX_SOURCE_KINDS = ["cli", "vscode", "appServer"]

ANSI = {
    "claude": "\033[38;5;173m",
    "codex": "\033[38;5;75m",
    "remote": "\033[1;35m",
    "live": "\033[1;32m",
    "bg": "\033[1;33m",
    "dim": "\033[2m",
    "reset": "\033[0m",
}


def warn(message):
    print(f"ai-resume: {message}", file=sys.stderr)


def one_line(text, limit=200):
    return " ".join((text or "").split())[:limit]


# Claude --------------------------------------------------------------------


def read_claude_transcript(path):
    """Extract id, cwd and the best available title from one transcript.

    Only lines that can carry a wanted field are JSON-decoded; transcripts
    are dominated by large assistant/tool records.
    """
    cwd = None
    entrypoint = None
    first_prompt = None
    titles = {}
    wanted = ('"custom-title"', '"ai-title"', '"agent-name"', '"last-prompt"')
    try:
        with open(path, encoding="utf-8", errors="replace") as transcript:
            for line in transcript:
                needs_cwd = cwd is None and '"cwd":"' in line
                needs_entrypoint = entrypoint is None and '"entrypoint":"' in line
                needs_prompt = first_prompt is None and '"type":"user"' in line
                if not (needs_cwd or needs_entrypoint or needs_prompt) and not any(
                    marker in line for marker in wanted
                ):
                    continue
                try:
                    record = json.loads(line)
                except ValueError:
                    continue
                if needs_cwd and record.get("cwd"):
                    cwd = record["cwd"]
                if needs_entrypoint and record.get("entrypoint"):
                    entrypoint = record["entrypoint"]
                if needs_prompt and record.get("type") == "user":
                    first_prompt = user_text(record) or None
                for field in ("customTitle", "aiTitle", "agentName", "lastPrompt"):
                    if record.get(field):
                        titles[field] = record[field]
    except OSError:
        return None
    title = next(
        (titles[f] for f in ("customTitle", "aiTitle", "agentName", "lastPrompt") if f in titles),
        first_prompt,
    )
    if not title:
        # Nothing was ever asked; `claude --resume` hides these too
        return None
    return {
        "tool": "claude",
        "id": path.stem,
        "cwd": cwd or "",
        "title": one_line(title),
        "label": one_line(titles.get("customTitle") or titles.get("aiTitle") or titles.get("agentName")),
        "time": path.stat().st_mtime,
        "flags": {"remote"} if entrypoint == "sdk-cli" else set(),
        "detail": one_line(titles.get("lastPrompt") or first_prompt, 1000),
        "source": entrypoint or "",
    }


def user_text(record):
    """First prompt text of a user record, skipping tool results and the
    `<command-...>`/`<system-reminder>` wrappers the harness injects."""
    content = (record.get("message") or {}).get("content")
    if isinstance(content, list):
        content = next(
            (block.get("text") for block in content
             if isinstance(block, dict) and block.get("type") == "text"),
            None,
        )
    if not isinstance(content, str) or content.lstrip().startswith("<"):
        return ""
    return content


def claude_transcripts():
    root = Path.home() / ".claude/projects"
    sessions = {}
    for path in root.glob("*/*.jsonl"):
        session = read_claude_transcript(path)
        if session:
            sessions[session["id"]] = session
    return sessions


def in_remote_cgroup(pid):
    try:
        return CLAUDE_REMOTE_UNIT in Path(f"/proc/{pid}/cgroup").read_text()
    except OSError:
        return False


def claude_running():
    if not shutil.which("claude"):
        return []
    try:
        output = subprocess.run(
            ["claude", "agents", "--json"],
            capture_output=True, text=True, timeout=20, check=True,
        ).stdout
        return json.loads(output)
    except (OSError, subprocess.SubprocessError, ValueError) as error:
        warn(f"claude agents --json failed: {error}")
        return []


def live_claude():
    # Interactive sessions can be missing from "claude agents". Match the
    # kernel start time as well as the PID to ignore stale registration files.
    for path in (Path.home() / ".claude/sessions").glob("*.json"):
        try:
            row = json.loads(path.read_text())
            pid = int(row["pid"])
            stat = Path(f"/proc/{pid}/stat").read_text()
            if int(stat.rsplit(")", 1)[1].split()[19]) == int(row["procStart"]):
                yield row
        except (OSError, ValueError, KeyError, TypeError, IndexError):
            continue


def claude_sessions():
    sessions = claude_transcripts()
    for agent in [*claude_running(), *live_claude()]:
        session_id = agent.get("sessionId")
        if not session_id:
            continue
        session = sessions.setdefault(session_id, {
            "tool": "claude", "id": session_id, "cwd": agent.get("cwd", ""),
            "title": agent.get("name", ""), "time": 0, "flags": set(), "detail": "",
        })
        session["cwd"] = agent.get("cwd") or session["cwd"]
        session["time"] = max(session["time"], (agent.get("startedAt") or 0) / 1000)
        if agent.get("updatedAt"):
            session["time"] = max(session["time"], agent["updatedAt"] / 1000)
        if agent.get("status"):
            session["status"] = agent["status"]
        bridge = agent.get("bridgeSessionId") or ""
        if re.fullmatch(r"(?:session|cse)_[a-zA-Z0-9_-]{8,128}", bridge):
            session["bridge"] = bridge
            session["flags"].add("remote")
        if in_remote_cgroup(agent.get("pid")):
            session["flags"].add("remote")
        if agent.get("kind") == "background":
            session["flags"].add("bg")
            # `claude attach` takes the agent-view name, not the session id
            session["attach"] = agent.get("name") or session_id
        else:
            session["flags"].add("live")
        if agent.get("name"):
            session["name"] = one_line(agent["name"])
    return list(sessions.values())


# Codex ---------------------------------------------------------------------


class AppServer:
    """Minimal newline-delimited JSON-RPC client for `codex app-server`."""

    def __init__(self):
        self.process = subprocess.Popen(
            ["codex", "app-server"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True,
        )
        self.next_id = 0

    def send(self, message):
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()

    def messages(self):
        return self.process.stdout

    def notify(self, method, params=None):
        message = {"method": method}
        if params is not None:
            message["params"] = params
        self.send(message)

    def request(self, method, params):
        self.next_id += 1
        self.send({"id": self.next_id, "method": method, "params": params})
        for line in self.messages():
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if message.get("id") != self.next_id:
                continue
            if "error" in message:
                raise RuntimeError(message["error"].get("message", "unknown error"))
            return message["result"]
        raise RuntimeError("app-server exited")

    def close(self):
        try:
            self.process.stdin.close()
        except OSError:
            pass
        self.process.terminate()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()


class RemoteServer(AppServer):
    """The running service knows which threads are actually working."""

    def __init__(self):
        import websocket

        transport = socket.socket(socket.AF_UNIX)
        try:
            transport.settimeout(4)
            transport.connect(str(CODEX_REMOTE_SOCKET))
            self.connection = websocket.create_connection("ws://localhost/", socket=transport, timeout=4)
        except Exception:
            transport.close()
            raise
        self.next_id = 0

    def send(self, message):
        self.connection.send(json.dumps(message))

    def messages(self):
        while line := self.connection.recv():
            yield line

    def close(self):
        self.connection.close()


def codex_threads(services=None):
    if not shutil.which("codex"):
        return []
    server = None
    threads = []
    try:
        if services is not None and CODEX_REMOTE_SOCKET.is_socket():
            server = RemoteServer()
        else:
            server = AppServer()
        server.request("initialize", {
            "clientInfo": {"name": "ai_resume", "version": "1.0"},
            "capabilities": {"experimentalApi": True},
        })
        server.notify("initialized")
        if isinstance(server, RemoteServer):
            services["codex"] = server.request("remoteControl/status/read", None)["status"]
        cursor = None
        while True:
            page = server.request("thread/list", {
                "archived": False, "limit": 200, "cursor": cursor,
                "sourceKinds": CODEX_SOURCE_KINDS,
            })
            threads.extend(page.get("data") or [])
            cursor = page.get("nextCursor")
            if not cursor or services is not None:
                break
    except (OSError, RuntimeError, ValueError) as error:
        if services is not None:
            raise
        warn(f"codex thread/list failed: {error}")
    finally:
        if server:
            server.close()

    sessions = []
    for thread in threads:
        preview = thread.get("preview") or ""
        if thread.get("threadSource") == "guardian_review" or not (preview or thread.get("name")):
            continue
        originator = thread.get("originator") or ""
        sessions.append({
            "tool": "codex",
            "id": thread["id"],
            "cwd": thread.get("cwd") or "",
            "title": one_line(thread.get("name") or preview),
            "label": one_line(thread.get("name")),
            "status": thread.get("status"),
            "time": thread.get("recencyAt") or thread.get("updatedAt") or 0,
            "flags": {"remote"} if originator.endswith("_remote") else set(),
            "detail": one_line(preview, 1000),
            "originator": originator,
        })
    return sessions


# Picker --------------------------------------------------------------------


def age(timestamp):
    seconds = max(0, time.time() - timestamp)
    for unit, size in (("d", 86400), ("h", 3600), ("m", 60)):
        if seconds >= size:
            return f"{int(seconds // size)}{unit}"
    return "now"


def short_path(path):
    home = str(Path.home())
    return "~" + path[len(home):] if path == home or path.startswith(home + "/") else path


def display(session):
    tool = session["tool"]
    tags = "".join(
        f"{ANSI[flag]}{flag}{ANSI['reset']} " for flag in ("remote", "live", "bg")
        if flag in session["flags"]
    )
    return (
        f"{ANSI[tool]}{tool:<6}{ANSI['reset']} {ANSI['dim']}{age(session['time']):>4}{ANSI['reset']} "
        f"{tags}{ANSI['dim']}{short_path(session['cwd'])}{ANSI['reset']}  {session['title']}"
    )


def list_rows(cwd_only):
    here = os.getcwd()
    sessions = claude_sessions() + codex_threads()
    if cwd_only:
        sessions = [s for s in sessions if s["cwd"] == here]
    sessions.sort(key=lambda s: (s["cwd"] != here, -s["time"]))
    for session in sessions:
        source = session.get("originator") or session.get("name") or session.get("source") or ""
        fields = [
            session["tool"], session["id"], session["cwd"],
            ",".join(sorted(session["flags"])), session.get("attach", ""),
            display(session), session["detail"] or session["title"], source,
        ]
        print("\t".join(field.replace("\t", " ") for field in fields))


def resume_command(tool, session_id, cwd, flags, attach):
    if tool == "claude":
        if "bg" in flags:
            return ["claude", "attach", attach or session_id]
        return ["claude", "--resume", session_id]
    if "remote" in flags and CODEX_REMOTE_SOCKET.is_socket():
        # Hand the thread back to the service that owns it, like `codex-phone`
        return ["codex", "--remote", f"unix://{CODEX_REMOTE_SOCKET}", "resume", session_id]
    return ["codex", "resume", session_id, "-C", cwd]


SESSION_ID = re.compile(r"[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}")


def activity(session):
    status = session.get("status") or {}
    if isinstance(status, dict):
        if set(status.get("activeFlags") or []) & {"waitingOnApproval", "waitingOnUserInput"}:
            return "waiting"
        status = status.get("type")
    if status in ("waiting", "waiting_for_input", "needs_input", "permission"):
        return "waiting"
    if status in ("active", "working", "running", "busy"):
        return "working"
    if status == "idle":
        return "idle"
    if session["flags"] & {"live", "bg"}:
        return "running"
    return "recent"


def dashboard():
    services = {"codex": "unavailable", "claude": "unavailable"}
    try:
        result = subprocess.run(["systemctl", "--user", "is-active", CLAUDE_REMOTE_UNIT],
                                capture_output=True, text=True, timeout=2)
        services["claude"] = result.stdout.strip() or "unavailable"
    except (OSError, subprocess.TimeoutExpired):
        pass
    try:
        sessions = codex_threads(services)
    except Exception as error:
        # A stale remote socket must not hide locally saved threads.
        warn(f"Codex remote status unavailable: {type(error).__name__}")
        services["codex"] = "unavailable"
        sessions = codex_threads()
    sessions.extend(claude_sessions())
    order = {"waiting": 0, "working": 1, "running": 1, "idle": 2, "recent": 3}
    sessions.sort(key=lambda row: (order[activity(row)], -row["time"]))
    rows = []
    for session in sessions:
        if not SESSION_ID.fullmatch(session["id"]):
            continue
        # The picker falls back to raw prompt text. Keep that on the host.
        rows.append({
            "tool": session["tool"], "id": session["id"],
            "title": session.get("label") or session.get("name") or "",
            "project": Path(session["cwd"]).name, "time": session["time"],
            "state": activity(session), "remote": "remote" in session["flags"],
            "bridge": session.get("bridge"),
        })
    return {"services": services, "sessions": rows[:200]}


def resume_id(tool, session_id, print_only=False):
    if tool not in ("codex", "claude") or not SESSION_ID.fullmatch(session_id):
        return 1
    sessions = codex_threads() if tool == "codex" else claude_sessions()
    for row in sessions:
        if row["id"] == session_id:
            return launch(tool, session_id, row["cwd"], row["flags"], row.get("attach"), print_only)
    warn("Session no longer available")
    return 1


def pick(args):
    self_command = f"{sys.executable} -I {os.path.abspath(__file__)} --list"
    query = " ".join(args.query)
    result = subprocess.run(
        [
            "fzf", "--ansi", "--delimiter", "\t", "--with-nth", "6",
            "--no-sort", "--query", query,
            "--prompt", "resume> ",
            "--header", "ctrl-d: this dir · ctrl-a: all dirs",
            "--bind", f"start:reload:{self_command}",
            "--bind", f"ctrl-d:reload:{self_command} --cwd-only",
            "--bind", f"ctrl-a:reload:{self_command}",
            "--preview", "printf '%s %s\\n%s\\n%s %s\\n\\n%s\\n' {1} {4} {2} {3} {8} {7}",
            "--preview-window", "down,8,wrap",
        ],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True, check=False,
    )
    if result.returncode != 0 or not result.stdout.strip():
        return result.returncode or 1
    tool, session_id, cwd, flags, attach = result.stdout.rstrip("\n").split("\t")[:5]
    flags = set(filter(None, flags.split(",")))
    return launch(tool, session_id, cwd, flags, attach, args.print)


def launch(tool, session_id, cwd, flags, attach, print_only=False):
    command = resume_command(tool, session_id, cwd, flags, attach)
    if print_only:
        print(f"cd {cwd} && {' '.join(command)}")
        return 0
    if cwd:
        if not os.path.isdir(cwd):
            warn(f"session directory no longer exists: {cwd}")
            return 1
        os.chdir(cwd)
    os.execvp(command[0], command)


def main():
    parser = argparse.ArgumentParser(description="Resume a Claude Code or Codex session.")
    parser.add_argument("query", nargs="*", help="Initial fzf query")
    parser.add_argument("--print", action="store_true", help="Print the command instead of running it")
    parser.add_argument("--list", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--cwd-only", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--json", action="store_true", help="List recent session metadata for the dashboard")
    parser.add_argument("--session", nargs=2, metavar=("TOOL", "UUID"), help="Resume a session by exact ID")
    args = parser.parse_args()
    if args.json:
        print(json.dumps(dashboard()))
        return 0
    if args.session:
        return resume_id(*args.session, print_only=args.print)
    if args.list:
        list_rows(args.cwd_only)
        return 0
    return pick(args)


if __name__ == "__main__":
    sys.exit(main())
