"""Process API and Linux signal helper regressions."""

import os
import signal
import socket
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, patch

from test_dashboard_hosts import definitions

processes = definitions("svcctl.py")["processes"]


class Processes(TestCase):
    def test_snapshot(self):
        report = processes.snapshot()
        self.assertGreater(report["memory"], 0)
        self.assertGreaterEqual(report["total"], report["idle"])
        self.assertGreater(report["hz"], 0)
        self.assertTrue(all("cmdline" not in row for row in report["processes"]))

    def test_stat_names_units_and_kernel_threads(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "2345"
            path.mkdir()
            (path / "status").write_text("Uid: 4 5 6 7\n")
            (path / "cgroup").write_text("0::/system.slice/sshd.service\n")
            fields = ["S"] + ["0"] * 21
            fields[11:13] = ["12", "20"]
            fields[19] = "42"
            fields[21] = "2"

            def sample():
                (path / "stat").write_text("2345 (a) b (c) " + " ".join(fields))
                return processes.read_process(2345, "boot", Path(root))

            row = sample()
            self.assertEqual(row["name"], "a) b (c")
            self.assertEqual((row["uid"], row["ticks"], row["started"]), (5, 32, 42))
            self.assertEqual(row["memory"], 2 * os.sysconf("SC_PAGE_SIZE"))
            self.assertTrue(row["protected"])
            (path / "cgroup").write_text("0::/system.slice/example.service\n")
            self.assertFalse(sample()["protected"])
            self.assertNotEqual(row["token"], sample()["token"])
            fields[6] = str(0x00200000)
            self.assertTrue(sample()["protected"])

    def test_reject_invalid_and_protected_targets(self):
        with patch("os.pidfd_open") as opened:
            for command in ["STOP 3", "TERM -1", "KILL 0", "TERM 45 extra"]:
                self.assertIn("error", processes.send_signal(command + " " + "a" * 64))
            opened.assert_not_called()
        with patch("signal.pidfd_send_signal") as send:
            pid = os.getpid()
            row = processes.read_process(pid, processes.boot_id())
            result = processes.send_signal(f"TERM {pid} {row['token']}")
            self.assertEqual(result["error"], "Protected process")
            send.assert_not_called()

    def test_socket_activation_and_ignored_term(self):
        with (
            tempfile.TemporaryDirectory() as directory,
            socket.socket(socket.AF_UNIX) as server,
        ):
            path = f"{directory}/action.sock"
            server.bind(path)
            server.listen()
            server.settimeout(4)
            with subprocess.Popen(
                [
                    sys.executable,
                    "-c",
                    (
                        "import signal; signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                        "print('ready', flush=True); signal.pause()"
                    ),
                ],
                stdout=subprocess.PIPE,
            ) as child:
                try:
                    self.assertEqual(child.stdout.readline(), b"ready\n")
                    token = processes.read_process(child.pid, processes.boot_id())[
                        "token"
                    ]
                    with (
                        patch.object(processes, "SOCKET", path),
                        ThreadPoolExecutor() as pool,
                    ):
                        reply = pool.submit(
                            processes.request_signal, ["TERM", str(child.pid), token]
                        )
                        connection, _ = server.accept()
                        with connection:
                            subprocess.run(
                                [sys.executable, "-IS", processes.__file__, "serve"],
                                stdin=connection,
                                stdout=connection,
                                timeout=4,
                                check=True,
                            )
                        self.assertEqual(
                            reply.result(),
                            {"sent": "TERM", "pid": child.pid, "exited": False},
                        )
                        self.assertIsNone(child.poll())
                finally:
                    child.kill()

    def test_deliver_only_to_selected_child(self):
        for action in ("TERM", "KILL"):
            with (
                self.subTest(action=action),
                subprocess.Popen(
                    [sys.executable, "-c", "import time; time.sleep(30)"]
                ) as child,
            ):
                try:
                    pid = child.pid
                    stale = processes.read_process(pid, "different boot")["token"]
                    self.assertIn(
                        "error", processes.send_signal(f"{action} {pid} {stale}")
                    )
                    self.assertIsNone(child.poll())
                    token = processes.read_process(pid, processes.boot_id())["token"]
                    self.assertEqual(
                        processes.send_signal(f"{action} {pid} {token}"),
                        {"sent": action, "pid": pid, "exited": True},
                    )
                    self.assertEqual(child.wait(3), -getattr(signal, "SIG" + action))
                    self.assertIn(
                        "error", processes.send_signal(f"{action} {pid} {token}")
                    )
                finally:
                    if child.poll() is None:
                        child.kill()


class ProcessApi(TestCase):
    def setUp(self):
        self.ns = definitions("svcctl.py")
        self.remote = Mock(
            return_value=subprocess.CompletedProcess([], 0, '{"processes":[]}', "")
        )
        self.ns.update(
            switchable={
                "Remote": {"hosts": ["host"], "user": "remote-control"},
                "Local": {"hosts": []},
            },
            remote_any=self.remote,
            ssh_key="key",
            forget_local_status=Mock(),
        )
        self.handler = Mock()
        self.handler.guarded.return_value = True

    def test_remote_and_guard(self):
        self.handler.path = "/api/svc/processes/Remote"
        self.ns["Handler"].do_GET(self.handler)
        self.remote.assert_called_once_with(
            ["host"], "processes", "remote-control", timeout=10
        )
        self.remote.reset_mock()
        self.handler.guarded.return_value = False
        self.ns["Handler"].do_GET(self.handler)
        self.handler.path += "/TERM/23/" + "a" * 64
        self.ns["Handler"].do_POST(self.handler)
        self.remote.assert_not_called()
        self.handler.guarded.return_value = True
        self.ns["Handler"].do_POST(self.handler)
        self.remote.assert_called_once_with(
            ["host"], "process-signal TERM 23 " + "a" * 64, "remote-control", timeout=10
        )

    def test_bad_requests(self):
        request = self.ns["process_request"]
        self.assertEqual(request("unknown")[0], 404)
        for bad in ["STOP 1", "KILL -1", "TERM 1; id", "TERM 1 %00"]:
            self.assertEqual(request("Remote", bad + " " + "a" * 64)[0], 400)
        self.remote.assert_not_called()
        self.remote.side_effect = subprocess.TimeoutExpired("ssh", 10)
        self.assertEqual(request("Remote")[0], 504)

    def test_local_action(self):
        with patch.object(
            processes, "request_signal", return_value={"error": "Process changed"}
        ) as send:
            self.assertEqual(
                self.ns["process_request"]("Local", "KILL 42 " + "c" * 64)[0], 409
            )
            send.assert_called_once_with(["KILL", "42", "c" * 64])
