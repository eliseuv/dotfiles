"""Host transport, batched probes and operation tracking."""

import json
import subprocess
import sys
from unittest import TestCase
from unittest.mock import Mock, patch

from test_dashboard_hosts import DASHBOARD, definitions

sys.path.insert(0, str(DASHBOARD.parents[1] / "services"))
import host_client
import host_status
from operations import Operations


class Transport(TestCase):
    def test_local_and_remote_contract(self):
        with patch("subprocess.run", return_value=subprocess.CompletedProcess([], 0, '{"ok":true}', "")) as run:
            with patch.dict("os.environ", {"SVCCTL_HOSTCTL": "/hostctl"}):
                self.assertTrue(host_client.request_json({"hosts": []}, "compare 1 2")["ok"])
            self.assertEqual(run.call_args.args[0], ["/hostctl", "compare 1 2"])
            with patch.object(host_client, "ssh_key", "fixture"):
                host_client.request({"hosts": ["target"], "user": "remote-control"}, "compare 1 2")
            self.assertEqual(run.call_args.args[0][-2:], ["remote-control@target", "compare 1 2"])

    def test_single_snapshot_and_partial_failure(self):
        config = {"units": ["a", "b"], "systemctl": "systemctl", "switchStatus": "switch-status",
                  "tailscale": "tailscale", "capabilities": ["switch"]}
        with patch("subprocess.run", side_effect=[
            subprocess.CompletedProcess([], 3, "active\ninactive\n"),
            subprocess.CompletedProcess([], 0, '{"ActiveState":"inactive"}'),
            subprocess.TimeoutExpired("tailscale", 4),
        ]) as run:
            snapshot = host_status.snapshot(config)
        self.assertEqual(run.call_args_list[0].args[0], ("systemctl", "is-active", "a", "b"))
        self.assertEqual(snapshot["units"], {"a": "active", "b": "inactive"})
        self.assertEqual(snapshot["switch"]["ActiveState"], "inactive")
        self.assertIsNone(snapshot["tailscale"])

    def test_one_request_per_machine_and_legacy_fallback(self):
        for legacy in (False, True):
            ns = definitions("svcctl.py")
            target = {"hosts": ["h"], "user": "remote-control", "machine": "h"}
            event = Mock()
            event.wait.side_effect = StopIteration
            ns.update(machine_of={"Host": "h", "Unit": "h"}, status_poke={"h": event},
                      remote_switch={"Host": "unknown"}, remote_switch_detail={}, pending_switch={},
                      probe_state={"h": {"state": "up"}}, remote_units={"Unit": {"unit": "u"}},
                      remote_unit_state={}, tailscalable={"Host": target}, tailscale_state={},
                      host_info={}, collect_tags=Mock())
            calls = []
            def request(target, command, timeout=20):
                calls.append(command)
                if legacy and command == "status":
                    return subprocess.CompletedProcess([], 1, "", "remote-control: refused: status")
                status = {"ActiveState": "inactive"}
                values = {"status": json.dumps({"switch": status, "units": {"u": "active"},
                                                  "tailscale": "Running"}),
                          "status u": "active", "switch-status": json.dumps(status),
                          "tailscale-status": '{"BackendState":"Running"}'}
                return subprocess.CompletedProcess([], 0, values[command], "")
            with patch.object(host_client, "request", request), self.assertRaises(StopIteration):
                ns["watch_host"]("h", target)
            self.assertEqual(calls, ["status", "switch-status", "tailscale-status", "status u"]
                             if legacy else ["status"])
            self.assertEqual(ns["remote_switch"]["Host"], "idle")
            self.assertEqual(ns["remote_unit_state"]["Unit"], "active")
            self.assertEqual(ns["tailscale_state"]["Host"], "on")


class Tracking(TestCase):
    def test_excludes_concurrent_starts_and_keeps_switch_identity(self):
        ops = Operations()
        self.assertTrue(ops.accept("h", "upgrade"))
        accepted = ops.snapshot()["h"]
        self.assertFalse(ops.accept("h", "rebase"))
        self.assertTrue(ops.accept("other", "push"))
        ops.update("h", "accepted", "starting")
        ops.observe("h", "switching", {"stage": "build"}, "new")
        running = ops.snapshot()["h"]
        self.assertEqual(running["state"], "running")
        self.assertEqual(running["id"], accepted["id"])
        ops.observe("h", "failed", {"message": "failed", "stage": "build"}, "new")
        self.assertEqual(ops.snapshot()["h"]["state"], "failed")
        self.assertTrue(ops.accept("h", "rebase"))
        ops.update("h", "succeeded", "rebase")
        ops.observe("h", "failed", {"stage": "build"}, "new")
        self.assertEqual(ops.snapshot()["h"]["kind"], "rebase")

    def test_sensitive_git_error_stays_in_authenticated_reply(self):
        ns = definitions("svcctl.py")
        ns.update(switchable={"h": {"hosts": []}})
        def reject(*args, **kwargs):
            self.assertEqual(ns["operations"].snapshot()["h"]["state"], "running")
            self.assertEqual(ns["config_request"]("h", "b"*64)[0], 409)
            return {"error": "private diagnostics"}
        with patch.object(host_client, "request_json", reject):
            code, body = ns["config_request"]("h", "a"*64, rebase=True)
        self.assertEqual(code, 409)
        self.assertEqual(body["error"], "private diagnostics")
        final = ns["operations"].snapshot()["h"]
        self.assertEqual(final["state"], "failed")
        self.assertNotIn("private", json.dumps(final))
