"""Local hostctl and restricted SSH transport for the same fixed verbs."""

import json
import os
import subprocess

ssh_key = None


def shared_connection():
    # One connection per host name, shared by every call to it and kept a
    # minute past the last: the watchers poll a host that's up every 30 s, so
    # it holds one login rather than taking one per poll. Keepalives close a
    # connection whose host went away without a word (Tailscale turned off,
    # unplugged) within ~9 s, so subsequent calls can open a fresh login.
    # Sockets in the runtime directory
    # and connections in the unit's cgroup both go with svcctl; %C keeps the
    # path within a socket's 108 bytes. Without that directory (tests, a
    # run by hand), each call logs in on its own.
    directory = os.environ.get("RUNTIME_DIRECTORY")
    if not directory:
        return []
    return [
        "-o", "ControlMaster=auto",
        "-o", f"ControlPath={directory}/ssh-%C",
        "-o", "ControlPersist=60",
        "-o", "ServerAliveInterval=3",
        "-o", "ServerAliveCountMax=2",
    ]


def remote(host, verb, user="remote-control", timeout=20):
    # The host's authorized_keys forces its remote-control command, which
    # only takes the verb from here. known_hosts comes from the system file
    # only; svcctl has no home to keep one in. -F /dev/null skips the system
    # ssh_config, whose gpg-agent `Match exec` runs through svcctl's nologin
    # shell and logs a refused login on every call; the system known_hosts
    # is ssh's default anyway.
    return subprocess.run(
        [
            "ssh",
            "-F", "/dev/null",
            "-i", ssh_key,
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=5",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "UserKnownHostsFile=/dev/null",
            *shared_connection(),
            f"{user}@{host}",
            verb,
        ],
        capture_output=True,
        text=True, errors="replace",
        timeout=timeout,
    )


def remote_any(hosts, verb, user="remote-control", timeout=20):
    # A lost reply can mean a mutation has already run. Only reads are
    # replayable after a timeout or an ambiguous SSH disconnect.
    read = verb.split()[0] in {
        "status", "switch-status", "switch-log", "tailscale-status", "config-status",
        "sessions", "processes", "generations", "diff", "compare", "tags",
    }
    result = timed_out = None
    for host in hosts:
        try:
            result = remote(host, verb, user, timeout)
        except subprocess.TimeoutExpired as error:
            if not read:
                raise
            timed_out = error
            continue
        if result.returncode != 255 or (not read and not result.stderr.startswith(
            ("ssh: Could not resolve hostname ", "ssh: connect to host ")
        )):
            return result
    if result is None:
        raise timed_out
    return result


def request(target, command, timeout=20):
    if target["hosts"]:
        if not ssh_key:
            raise RuntimeError("no SSH key")
        return remote_any(target["hosts"], command, target["user"], timeout=timeout)
    return subprocess.run(
        [os.environ.get("SVCCTL_HOSTCTL", "hostctl"), command],
        capture_output=True, text=True, errors="replace", timeout=timeout,
    )


def request_json(target, command, timeout=20):
    result = request(target, command, timeout)
    if result.returncode:
        raise ValueError(result.stderr.strip() or f"exit {result.returncode}")
    return json.loads(result.stdout)


def legacy_snapshot(target, switches, tails, units):
    # Hosts still running the previous forced command only accept individual reads.
    report = {"units": {}}
    commands = (["switch-status"] if switches else []) + (["tailscale-status"] if tails else [])
    for command in commands + ["status " + unit for unit in units]:
        try:
            result = request(target, command)
            if result.returncode:
                continue
            if command == "switch-status":
                report["switch"] = result.stdout
            elif command == "tailscale-status":
                report["tailscale"] = json.loads(result.stdout)["BackendState"]
            else:
                report["units"][command[7:]] = result.stdout.strip()
        except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired):
            continue
    return report
