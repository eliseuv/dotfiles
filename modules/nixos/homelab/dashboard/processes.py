"""Linux process snapshots and the socket-activated dashboard signal helper."""

import hashlib
import json
import os
import pwd
import re
import select
import signal
import socket
import sys
from pathlib import Path

SOCKET = "/run/dashboard-signal.sock"
SIGNALS = {"TERM": signal.SIGTERM, "KILL": signal.SIGKILL}
PROTECTED = {
    "systemd",
    "init",
    "systemd-logind",
    "systemd-udevd",
    "systemd-journald",
    "systemd-resolved",
    "systemd-networkd",
    "dbus",
    "dbus-broker",
    "sshd",
    "tailscaled",
    "NetworkManager",
    "dhcpcd",
    "nginx",
    "svcctl",
    "dotfiles-switch",
    "dotfiles-home-switch",
    "dotfiles-system-test",
    "dashboard-signal",
}


def boot_id():
    return Path("/proc/sys/kernel/random/boot_id").read_text().strip()


def read_process(pid, boot, root=Path("/proc")):
    directory = root / str(pid)
    # comm can contain spaces, newlines and closing parentheses.
    stat = (directory / "stat").read_bytes()
    name, _, rest = stat.partition(b"(")[2].rpartition(b") ")
    fields = rest.split()
    uid = int(
        next(
            line
            for line in (directory / "status").read_bytes().splitlines()
            if line.startswith(b"Uid:")
        ).split()[2]
    )
    cgroup = (directory / "cgroup").read_bytes()
    units = [
        part.split("@")[0].removesuffix(".service")
        for part in cgroup.decode(errors="replace").strip().split("/")
        if part.endswith(".service")
    ]
    started = int(fields[19])
    identity = hashlib.sha256(
        b"\0".join(
            [
                f"{boot}:{pid}:{started}:{uid}".encode(),
                name,
                cgroup,
            ]
        )
    ).hexdigest()
    comm = name.decode(errors="replace")
    protected = (
        pid <= 1
        or pid == os.getpid()
        or fields[0] in (b"Z", b"X")
        or bool(int(fields[6]) & 0x00200000)  # PF_KTHREAD
        or comm in PROTECTED
        or comm.startswith(("systemd-", "sshd-"))
        or any(unit in PROTECTED for unit in units)
    )
    return {
        "pid": pid,
        "token": identity,
        "name": comm,
        "uid": uid,
        "unit": units[-1] if units else "",
        "state": fields[0].decode(),
        "ticks": int(fields[11]) + int(fields[12]),
        "started": started,
        "memory": int(fields[21]) * os.sysconf("SC_PAGE_SIZE"),
        "protected": protected,
    }


def snapshot():
    boot = boot_id()
    cpu = list(map(int, Path("/proc/stat").read_text().splitlines()[0].split()[1:9]))
    memory = {
        line.split(":")[0]: int(line.split()[1]) * 1024
        for line in Path("/proc/meminfo").read_text().splitlines()
    }
    users = {}
    rows = []
    for entry in os.scandir("/proc"):
        if not entry.name.isdigit() or int(entry.name) == os.getpid():
            continue
        try:
            row = read_process(int(entry.name), boot)
        except (OSError, StopIteration, IndexError, ValueError):
            continue  # Exited during sampling, or inaccessible.
        uid = row["uid"]
        if uid not in users:
            try:
                users[uid] = pwd.getpwuid(uid).pw_name
            except KeyError:
                users[uid] = str(uid)
        row["user"] = users[uid]
        rows.append(row)
    return {
        "boot": boot,
        "total": sum(cpu),
        "idle": cpu[3] + cpu[4],
        "hz": os.sysconf("SC_CLK_TCK"),
        "uptime": float(Path("/proc/uptime").read_text().split()[0]),
        "cores": os.cpu_count(),
        "load": os.getloadavg(),
        "memory": memory["MemTotal"],
        "available": memory["MemAvailable"],
        "swap": memory["SwapTotal"],
        "swap_free": memory["SwapFree"],
        "processes": rows,
    }


def send_signal(request):
    match = re.fullmatch(r"(TERM|KILL) ([1-9][0-9]{0,6}) ([a-f0-9]{64})", request)
    if not match:
        return {"error": "Invalid process action"}
    action, number, token = match.groups()
    pid = int(number)
    try:
        # Pin the task before re-reading /proc. Even if it exits and the PID
        # is reused between validation and delivery, the fd cannot retarget.
        fd = os.pidfd_open(pid)
        try:
            row = read_process(pid, boot_id())
            if row["token"] != token:
                return {"error": "Process changed. Refresh and select it again."}
            if row["protected"]:
                return {"error": "Protected process"}
            signal.pidfd_send_signal(fd, SIGNALS[action])
            # The pidfd becomes readable on exit. TERM may be handled or ignored.
            events = select.poll()
            events.register(fd, select.POLLIN)
            exited = bool(events.poll(700))
        finally:
            os.close(fd)
    except (FileNotFoundError, ProcessLookupError, StopIteration):
        return {"error": "Process already exited"}
    except OSError as error:
        return {"error": error.strerror}
    return {"sent": action, "pid": pid, "exited": exited}


def request_signal(args):
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(5)
        client.connect(SOCKET)
        client.sendall((" ".join(args) + "\n").encode())
        with client.makefile() as stream:
            return json.loads(stream.readline(4096))


if __name__ == "__main__":
    if sys.argv[1:] == ["serve"]:
        result = send_signal(sys.stdin.readline(128).removesuffix("\n"))
    elif sys.argv[1:] == ["processes"]:
        result = snapshot()
    elif len(sys.argv) == 5 and sys.argv[1] == "process-signal":
        result = request_signal(sys.argv[2:])
    else:
        sys.exit("Unknown process command")
    print(json.dumps(result))
