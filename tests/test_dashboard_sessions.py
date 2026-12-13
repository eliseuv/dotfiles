"""Check the picker/dashboard boundary without opening real conversations."""

import importlib.util
import json
import os
from pathlib import Path
import tempfile
from unittest import TestCase
from unittest.mock import Mock, patch

from test_dashboard_hosts import ROOT, definitions

spec = importlib.util.spec_from_file_location(
    "ai_resume", ROOT / "modules/home/core/shell/ai/ai-resume.py"
)
ai = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ai)
helper = definitions("svcctl.py")["agent_sessions"]
SESSION = "12345678-1234-1234-a123-123456789abc"


class Discovery(TestCase):
    def test_description_is_not_a_prompt_or_full_path(self):
        with tempfile.TemporaryDirectory() as home:
            path = Path(home) / f"{SESSION}.jsonl"
            path.write_text(json.dumps({
                "cwd": "/private/project", "type": "last-prompt", "lastPrompt": "private text"
            }, separators=(",", ":")))
            session = ai.read_claude_transcript(path)
        with (
            patch.object(ai, "claude_sessions", return_value=[session]),
            patch.object(ai, "codex_threads", return_value=[]),
            patch.object(ai.subprocess, "run", return_value=Mock(stdout="active")),
        ):
            data = ai.dashboard()
        self.assertNotIn("private", json.dumps(data))
        self.assertEqual(data["sessions"][0]["project"], "project")
        self.assertEqual(data["services"]["claude"], "active")

    def test_live_status_and_bridge(self):
        agent = {"sessionId": SESSION, "status": "idle", "bridgeSessionId": "session_abcdefgh"}
        with (
            patch.object(ai, "claude_transcripts", side_effect=dict),
            patch.object(ai, "claude_running", return_value=[]),
            patch.object(ai, "live_claude", return_value=[agent]),
        ):
            row = ai.claude_sessions()[0]
            self.assertEqual(row["bridge"], agent["bridgeSessionId"])
            self.assertEqual(ai.activity(row), "idle")
            agent["bridgeSessionId"] = "https://example.org"
            self.assertNotIn("bridge", ai.claude_sessions()[0])
        for flag in ["waitingOnApproval", "waitingOnUserInput"]:
            self.assertEqual(ai.activity({"status": {"type": "active", "activeFlags": [flag]}}), "waiting")
        self.assertEqual(ai.activity({"status": {"type": "active"}}), "working")
        self.assertEqual(ai.activity({"status": {"type": "notLoaded"}, "flags": {"remote"}}), "recent")

    def test_resume_uses_host_discovery_and_picker_command(self):
        row = {"id": SESSION, "flags": {"remote"}, "cwd": "/project"}
        with (
            patch.object(ai, "codex_threads", return_value=[row]),
            patch.object(ai, "CODEX_REMOTE_SOCKET") as sock,
            patch.object(ai.os.path, "isdir", return_value=True),
            patch.object(ai.os, "chdir") as chdir,
            patch.object(ai.os, "execvp") as execute,
        ):
            self.assertEqual(ai.resume_id("codex", "0" * 8 + SESSION[8:]), 1)
            execute.assert_not_called()
            ai.resume_id("codex", SESSION)
            chdir.assert_called_once_with("/project")
            execute.assert_called_once_with("codex", ["codex", "--remote", f"unix://{sock}", "resume", SESSION])


class Launch(TestCase):
    def test_ticket_bound_to_one_session_and_one_use(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            ticket = helper.serve(root, f"session-ticket claude {SESSION}")["ticket"]
            self.assertEqual(helper.consume(root, ticket), ("claude", SESSION))
            with self.assertRaises(FileNotFoundError):
                helper.consume(root, ticket)
            ticket = helper.prepare(root, f"codex {SESSION}")["ticket"]
            os.utime(root / ticket, (1, 1))
            with self.assertRaises(ValueError):
                helper.consume(root, ticket)
            with self.assertRaises(ValueError):
                helper.consume(root, "../other")
            for selection in ["shell " + SESSION, "codex --help", "claude " + SESSION + " extra"]:
                with self.assertRaises(ValueError):
                    helper.prepare(root, selection)

    def test_authorized_targets_and_fixed_remote_commands(self):
        ns = definitions("svcctl.py")
        remote = Mock(return_value=Mock(returncode=0, stdout='{"services": {}, "sessions": []}'))
        ns.update(switchable={"host": {"hosts": ["test"], "user": "remote-control"}},
                  ssh_key=True, remote_any=remote)
        request = ns["session_request"]
        self.assertEqual(request("unknown")[0], 404)
        self.assertEqual(request("host", f"claude {SESSION}; exit")[0], 400)
        remote.assert_not_called()
        self.assertEqual(request("host")[0], 200)
        self.assertEqual(remote.call_args.args[1], "sessions")
        remote.return_value.stdout = json.dumps({"ticket": "a" * 64})
        self.assertEqual(request("host", "codex " + SESSION)[0], 200)
        self.assertEqual(remote.call_args.args[1], "session-ticket codex " + SESSION)
        remote.return_value.stdout = "{}"
        self.assertEqual(request("host", "codex " + SESSION)[0], 502)
