"""Test the host Git operations using a disposable file-only origin."""

import contextlib
import fcntl
import os
import subprocess
import tempfile
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, patch

from test_dashboard_hosts import definitions

config = definitions("svcctl.py")["config_push"]


class ConfigPush(TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(contextlib.chdir(root))
        self.enterContext(
            patch.dict(
                os.environ,
                {
                    "GIT_CONFIG_NOSYSTEM": "1",
                    "GIT_CONFIG_GLOBAL": "/dev/null",
                    "GIT_ALLOW_PROTOCOL": "file",
                    "HOME": str(root),
                    "DOTFILES_PUSH_URL": str(root / "remote.git"),
                    "DOTFILES_PUSH_KEY": str(root / "deploy-key"),
                },
            )
        )
        (root / "deploy-key").write_text("key\n")
        self.git("init", "-q", "--bare", "--initial-branch=master", "remote.git")
        self.git("init", "-q", "--initial-branch=master", "host")
        self.enterContext(contextlib.chdir(root / "host"))
        self.git("config", "user.name", "Test")
        self.git("config", "user.email", "test@example.invalid")
        self.git("config", "push.followTags", "true")
        self.git("remote", "add", "origin", str(root / "remote.git"))
        Path("config").write_text("original\n")
        self.git("add", "config")
        self.git("commit", "-qm", "base")
        self.git("push", "-q", "origin", "master")

    def git(self, *args):
        return subprocess.check_output(["git", *args], text=True).strip()

    def compare(self):
        return config.compare("host")[0]

    def test_tracked_edits_and_host_tags_only(self):
        self.assertTrue(self.compare()["blocked"])
        self.git("commit", "--allow-empty", "-qm", "local")
        for name in ("host-12", "other-12", "host-release"):
            self.git("tag", "-am", name, name)
        Path("config").write_text("tracked\n")
        Path("private").write_text("untracked\n")
        report = self.compare()
        self.assertEqual(
            (report["ahead"], report["behind"], report["changed"]), (1, 0, 1)
        )
        self.assertEqual(report["tags"], ["host-12"])
        result = config.publish("host", report["token"], check_idle=Mock())
        self.assertEqual(result["pushed"], self.git("rev-parse", "HEAD"))
        self.assertTrue(self.git("log", "-1", "--format=%s").startswith("wip:"))
        self.assertEqual(self.git("ls-tree", "--name-only", "HEAD"), "config")
        self.assertEqual(self.git("--git-dir=../remote.git", "tag"), "host-12")
        self.assertEqual(self.compare()["ahead"], 0)
        self.assertTrue(self.compare()["blocked"])

    def advance_origin(self):
        self.git("clone", "-q", "../remote.git", "../other")
        Path("../other/config").write_text("upstream\n")
        self.git(
            "-C",
            "../other",
            "-c",
            "user.name=Other",
            "-c",
            "user.email=o@example.invalid",
            "commit",
            "-qam",
            "remote",
        )
        self.git("-C", "../other", "push", "-q", "origin", "master")

    def rebase(self, report):
        with patch.object(config, "ensure_idle") as idle:
            result = config.serve("host", "config-rebase " + report["token"])
            idle.assert_called_once()
            return result

    def test_rebase_fast_forward_without_deploy_key(self):
        self.advance_origin()
        report = self.compare()
        self.assertFalse(report["rebase_blocked"])
        with patch.dict(os.environ):
            os.environ.pop("DOTFILES_PUSH_URL")
            self.assertEqual(self.rebase(report)["rebased"], report["remote"])
        self.assertEqual(Path("config").read_text(), "upstream\n")
        with self.assertRaisesRegex(ValueError, "already contains"):
            self.rebase(self.compare())

    def test_rebase_replays_without_push_or_retag(self):
        self.advance_origin()
        Path("local").write_text("mine")
        self.git("add", "local")
        self.git("commit", "-qm", "local")
        self.git("tag", "host-7")
        Path("untracked").write_text("private")
        report = self.compare()
        result = self.rebase(report)
        self.assertEqual(self.git("rev-parse", "HEAD"), result["rebased"])
        self.assertEqual(self.git("rev-parse", "HEAD^"), report["remote"])
        self.assertEqual(self.git("rev-parse", "host-7"), report["local"])
        self.assertEqual(
            self.git("--git-dir=../remote.git", "rev-parse", "master"), report["remote"]
        )
        self.assertEqual(Path("local").read_text(), "mine")
        self.assertEqual(Path("untracked").read_text(), "private")

    def test_rebase_conflict_aborts(self):
        self.advance_origin()
        Path("config").write_text("mine\n")
        self.git("commit", "-qam", "local")
        report = self.compare()
        with self.assertRaisesRegex(ValueError, "aborted.*config"):
            self.rebase(report)
        self.assertEqual(self.git("rev-parse", "HEAD"), report["local"])
        self.assertEqual(self.git("branch", "--show-current"), "master")
        self.assertEqual(self.git("status", "--porcelain"), "")
        self.assertEqual(Path("config").read_text(), "mine\n")
        self.assertFalse(config.operation_in_progress())

    def test_rebase_rejects_stale_dirty_or_busy_checkout(self):
        self.advance_origin()
        report = self.compare()
        with patch.object(config, "ensure_idle", side_effect=ValueError("busy")):
            with self.assertRaisesRegex(ValueError, "busy"):
                config.serve("host", "config-rebase " + report["token"])
        Path("config").write_text("edit")
        with self.assertRaisesRegex(ValueError, "changed"):
            self.rebase(report)
        with self.assertRaisesRegex(ValueError, "tracked edits"):
            self.rebase(self.compare())
        self.git("add", "config")
        Path("config").write_text("original\n")
        with self.assertRaisesRegex(ValueError, "tracked edits"):
            self.rebase(self.compare())
        self.assertEqual(self.git("show", ":config"), "edit")
        self.assertEqual(self.git("rev-parse", "HEAD"), report["local"])

    def test_rebase_requires_master_and_preserves_existing_operation(self):
        self.advance_origin()
        marker = Path(".git/rebase-merge")
        marker.mkdir()
        with self.assertRaisesRegex(ValueError, "current Git operation"):
            self.rebase(self.compare())
        marker.rmdir()
        self.git("checkout", "-qb", "topic")
        with self.assertRaisesRegex(ValueError, "Check out master"):
            self.rebase(self.compare())

    def test_live_remote_and_divergence(self):
        original = self.git("rev-parse", "origin/master")
        self.advance_origin()
        self.assertEqual(self.compare()["behind"], 1)
        self.assertEqual(self.git("rev-parse", "origin/master"), original)
        self.git("commit", "--allow-empty", "-qm", "local")
        report = self.compare()
        self.assertEqual((report["ahead"], report["behind"]), (1, 1))
        tree = config.serve("host", "config-status")["tree"]
        self.assertEqual(tree["local"]["commits"], [report["local"]])
        self.assertEqual(tree["remote"]["commits"], [report["remote"]])
        self.assertEqual(tree["shared"]["commits"], [original])
        self.assertEqual(tree["subjects"][report["remote"]], "remote")
        with self.assertRaisesRegex(ValueError, "diverged"):
            config.publish("host", report["token"], check_idle=Mock())

    def test_tree_keeps_older_running_commit_and_shared_tip(self):
        base = self.git("rev-parse", "HEAD")
        self.git("commit", "--allow-empty", "-qm", "running")
        running = self.git("rev-parse", "HEAD")
        for i in range(7):
            self.git("commit", "--allow-empty", "-qm", f"newer {i}")
        with patch.object(config, "running_commit", return_value=running):
            report = config.serve("host", "config-status")
        self.assertEqual(report["token"], self.compare()["token"])
        tree = report["tree"]
        self.assertEqual(tree["local"]["commits"][-1], running)
        self.assertEqual(tree["local"]["positions"], [0, 1, 2, 3, 7])
        self.assertEqual(tree["shared"]["commits"], [base])
        self.assertFalse(tree["remote"]["commits"])
        self.git("push", "-q", "origin", "master")
        synced = config.commit_tree(report["local"], report["local"], running, {})
        self.assertFalse(synced["local"]["commits"])
        self.assertIn(running, synced["shared"]["commits"])

    def test_history_pins_latest_reachable_generation_per_host(self):
        base = self.git("rev-parse", "HEAD")
        self.git("tag", "lab-node-10")
        self.git("tag", "-am", "shared", "GLaDOS-366")
        self.git("tag", "release")
        self.git("push", "-q", "origin", "--tags")
        self.git("tag", "-d", "GLaDOS-366", "lab-node-10")
        self.git("commit", "--allow-empty", "-qm", "previous")
        self.git("tag", "lab-node-9")
        self.git("commit", "--allow-empty", "-qm", "local tags")
        other = self.git("rev-parse", "HEAD")
        self.git("tag", "-am", "local", "host-12")
        self.git("tag", "other-3")
        for i in range(6):
            self.git("commit", "--allow-empty", "-qm", f"newer {i}")
        self.git("push", "-q", "--no-follow-tags", "origin", "master")
        report = config.serve("host", "config-status")
        self.assertEqual(report["tags"], ["host-12"])
        self.assertEqual(report["token"], self.compare()["token"])
        tree = report["tree"]
        self.assertEqual(tree["shared"]["positions"], [0, 1, 2, 3, 6, 8])
        self.assertEqual(
            tree["tags"],
            {
                base: ["GLaDOS-366", "lab-node-10"],
                other: ["host-12", "other-3"],
            },
        )

    def test_recheck_before_committing(self):
        Path("config").write_text("first")
        report = self.compare()
        Path("config").write_text("changed")
        with self.assertRaisesRegex(ValueError, "changed"):
            config.publish("host", report["token"], check_idle=Mock())
        self.assertEqual(self.git("rev-parse", "HEAD"), report["local"])
        self.git("checkout", "-qb", "topic")
        self.assertIn("Check out master", self.compare()["blocked"])

    def test_tags_only_and_conflicts(self):
        self.git("tag", "-am", "first", "host-4")
        report = self.compare()
        self.assertFalse(report["blocked"])
        config.publish("host", report["token"], check_idle=Mock())
        self.git("tag", "-fam", "different", "host-4")
        self.assertIn("Conflicting", self.compare()["blocked"])

    def test_running_switch_blocks_wip(self):
        Path("config").write_text("edited")
        report = self.compare()
        active = subprocess.CompletedProcess([], 0, b"inactive\ninactive\nactivating\ninactive\n")
        with (
            patch.object(config, "compare", return_value=(report, {}, b"")),
            patch("subprocess.run", return_value=active),
            self.assertRaisesRegex(ValueError, "switch is active"),
        ):
            config.serve("host", "config-push " + report["token"])
        self.assertEqual(self.git("rev-parse", "HEAD"), report["local"])

    def test_upgrade_blocks_git_actions(self):
        active = subprocess.CompletedProcess([], 0, b"inactive\ninactive\ninactive\nactivating\n")
        with patch("subprocess.run", return_value=active) as run:
            with self.assertRaisesRegex(ValueError, "switch is active"):
                config.ensure_idle()
            self.assertIn("dotfiles-upgrade.service", run.call_args.args[0])

    def test_busy_checkout(self):
        lock = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
        self.addCleanup(os.close, lock)
        fcntl.flock(lock, fcntl.LOCK_EX)
        with self.assertRaisesRegex(ValueError, "in progress"):
            config.serve("host", "config-push " + "a" * 64)

    def test_failed_push_keeps_wip_for_retry(self):
        Path("config").write_text("ready")
        report = self.compare()
        self.git(
            "--git-dir=../remote.git", "config", "receive.hideRefs", "refs/heads/master"
        )
        with self.assertRaisesRegex(ValueError, "committed locally"):
            config.publish("host", report["token"], check_idle=Mock())
        self.assertEqual(self.compare()["ahead"], 1)
        self.assertEqual(self.compare()["changed"], 0)

    def test_push_needs_the_deploy_key(self):
        command = "config-push " + "a" * 64
        with patch.dict(os.environ):
            os.environ.pop("DOTFILES_PUSH_URL")
            with self.assertRaisesRegex(ValueError, "No deploy key"):
                config.serve("host", command)
        with patch.dict(os.environ, {"DOTFILES_PUSH_KEY": "/nonexistent"}):
            with self.assertRaisesRegex(ValueError, "missing or unreadable"):
                config.serve("host", command)

    def test_push_failures_are_told_apart(self):
        def failing(stderr):
            error = subprocess.CalledProcessError(1, "git", stderr=stderr)
            return patch.object(config.subprocess, "run", side_effect=error)

        for stderr, expected in (
            (b"git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository.\n", "deploy key"),
            (b"Host key verification failed.\nfatal: Could not read from remote repository.\n", "deploy key"),
            (b"ssh: Could not resolve hostname github.com\nfatal: Could not read from remote repository.\n", "Network"),
            (b" ! [remote rejected] master -> master (cannot lock ref)\nerror: failed to push some refs\n", "rejected"),
        ):
            with failing(stderr), self.assertRaisesRegex(ValueError, expected) as caught:
                config.git("push")
            self.assertNotIn("github.com:", str(caught.exception))
        timeout = subprocess.TimeoutExpired("git", 1)
        with patch.object(config.subprocess, "run", side_effect=timeout):
            with self.assertRaisesRegex(ValueError, "timed out"):
                config.git("push")

    def test_remote_guard_and_fixed_verbs(self):
        ns = definitions("svcctl.py")
        remote = Mock(
            return_value=subprocess.CompletedProcess([], 0, '{"token":"t"}', "")
        )
        ns.update(
            remote_any=remote,
            ssh_key="key",
            forget_local_status=Mock(),
            switchable={"Host": {"hosts": ["host"], "user": "remote-control"}},
        )
        handler = Mock(path="/api/svc/config/Host")
        handler.guarded.return_value = False
        ns["Handler"].do_GET(handler)
        ns["Handler"].do_POST(handler)
        self.assertEqual(ns["config_request"]("Host", "bad")[0], 400)
        remote.assert_not_called()
        handler.guarded.return_value = True
        ns["Handler"].do_GET(handler)
        self.assertEqual(remote.call_args.args[1], "config-status")
        handler.path += "/" + "a" * 64
        ns["Handler"].do_POST(handler)
        self.assertEqual(remote.call_args.args[1], "config-push " + "a" * 64)
        handler.path = "/api/svc/config/Host/rebase/" + "b" * 64
        remote.return_value = subprocess.CompletedProcess([], 0, '{"rebased":"rev"}', "")
        ns["Handler"].do_POST(handler)
        self.assertEqual(remote.call_args.args[1], "config-rebase " + "b" * 64)
        handler.reply.assert_called_with(200, {"rebased": "rev"})
        remote.reset_mock()
        handler.path = "/api/svc/config/Host/rebase/invalid"
        ns["Handler"].do_POST(handler)
        remote.assert_not_called()
