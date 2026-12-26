"""svcctl LISTEN CONFIG_JSON [SSH_KEY]: start/stop/restart a fixed set of
systemd units for the dashboard's tile buttons (controls.nix). LISTEN is
`socket`, to serve on the socket systemd passes (svcctl.socket, which only
nginx may connect to), or a loopback TCP port, for tests and runs by hand.
CONFIG_JSON holds these sections:
`units` maps tile names to {unit, hosts, user}; nothing else can be
touched. With `hosts` empty the unit is here, and polkit enforces the same
list; otherwise it's on another host, driven through the SSH login below,
whose forced command enforces its own list. `wake` maps tile names to
{mac, host, poweroff} for tiles that wake another machine: Wake-on-LAN
instead of a unit. Those with `poweroff` are powered off by an SSH login to
`host`, its LAN name, with SSH_KEY, which the host pins to its remote-control
forced command. `probes` maps machines to {hosts, lan, mac}: pinged for
whether they're up, once per machine, and every tile acting on another machine
names it as `machine`; "windows" for a wakeable one answering as Windows.
`reboot` and `switch` map tile names to {hosts} for hosts that can be
rebooted, or whose system, test or home switch can be started: here when `hosts`
is empty, otherwise through the same SSH login, trying each name in turn until
one connects. `tailscale` likewise maps tiles to {hosts} whose Tailscale can
be turned on and off, always through that login. `ports` maps tiles to
{hosts, ports}: TCP ports reported open or closed, on this host when `hosts`
is empty. `tiles` and `tailnet`, what every client shows of the tiles, are
served as is. `pages`, when present, configures the host pages' API under
/api/hosts/ (host_pages.py), whose reports and diffs it keeps in
$STATE_DIRECTORY and which logs in to hosts the same way.
Also serves per-service resource usage, read from the cgroup tree."""

import json
import os
import re
import socket
import subprocess
import sys
import threading
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote

import agent_sessions
import config_push
import host_pages
import processes

# Keys each entry of a section needs. A config that lacks one, or names a
# machine with no probe, stops svcctl at startup saying so, rather than as a
# KeyError in some thread or request later.
REQUIRED_KEYS = {
    "units": {"unit", "hosts", "user", "machine"},
    "wake": {"mac", "host", "user", "poweroff", "machine"},
    "reboot": {"hosts", "user", "machine"},
    "switch": {"hosts", "user", "machine"},
    "tailscale": {"hosts", "user", "machine"},
    "ports": {"hosts", "ports", "machine"},
    "probes": {"hosts", "lan", "mac"},
}
PAGE_KEYS = {"tile", "hosts", "user", "switch"}


def config_problems(config):
    problems = [
        f"no `{section}` section"
        for section in [*REQUIRED_KEYS, "tiles", "tailnet"]
        if section not in config
    ]
    probes = config.get("probes", {})
    for section, keys in REQUIRED_KEYS.items():
        for name, entry in config.get(section, {}).items():
            missing = keys - entry.keys()
            if missing:
                problems.append(f"{section}.{name}: no {', '.join(sorted(missing))}")
            if entry.get("machine") is not None and entry["machine"] not in probes:
                problems.append(f"{section}.{name}: machine {entry['machine']} has no probe")
    if "pages" in config:
        pages = config["pages"]
        problems += [f"pages: no {key}" for key in ("hosts", "eval_file", "host_report") if key not in pages]
        for name, entry in pages.get("hosts", {}).items():
            missing = PAGE_KEYS - entry.keys()
            if missing:
                problems.append(f"pages.hosts.{name}: no {', '.join(sorted(missing))}")
    return problems


listen = sys.argv[1]
with open(sys.argv[2]) as file:
    config = json.load(file)
if problems := config_problems(config):
    sys.exit("svcctl: unusable config:\n  " + "\n  ".join(problems))
units = config["units"]
wakeable = config["wake"]
rebootable = config["reboot"]
switchable = config["switch"]
tailscalable = config["tailscale"]
port_targets = config["ports"]
machines = config["probes"]
tile_list = {"tiles": config["tiles"], "tailnet": config["tailnet"]}
ssh_key = sys.argv[3] if len(sys.argv) > 3 else None

ACTIONS = {"start", "stop", "restart"}
SWITCH_UNIT = "dotfiles-switch.service"
HOME_SWITCH_UNIT = "dotfiles-home-switch.service"
TEST_UNIT = "dotfiles-system-test.service"
# POST action -> the unit it starts here, also the remote verb's. All four units
# share one status (services/dotfiles-switch.nix), so they're tracked as one
# switch.
SWITCH_ACTIONS = {
    "switch": SWITCH_UNIT,
    "home-switch": HOME_SWITCH_UNIT,
    "system-test": TEST_UNIT,
    "upgrade": "dotfiles-upgrade.service",
}
# switch-status (services/_switch-status.nix), for this host's own switch.
SWITCH_STATUS = os.environ.get("SVCCTL_SWITCH_STATUS")
# A switch started from here that hasn't begun to run this long after is
# taken not to have started at all.
SWITCH_START_GRACE = 60


local_units = {name: target["unit"] for name, target in units.items() if not target["hosts"]}
remote_units = {name: target for name, target in units.items() if target["hosts"]}

# Tile name -> the machine (in `machines`) whose probe tells whether it's up:
# wake tiles, and remote reboot, switch, tailscale, unit and ports tiles.
machine_of = {
    name: target["machine"]
    for targets in (wakeable, rebootable, switchable, tailscalable, remote_units, port_targets)
    for name, target in targets.items()
    if target.get("machine")
}

# Machine -> {state, lan, rtt}, kept fresh by probe() rather than pinged per
# request: a sleeping host's mDNS lookup alone takes ~9s to fail. `state` is
# "up"/"down"/"unknown", or "windows" for a machine it can wake that booted
# into Windows; `lan` whether that one answered on the LAN, where its wake
# and power-off reach it; `rtt` the answer's round trip in ms, None while
# down. Replaced whole, so a reader never sees half of one probe.
probe_state = {machine: {"state": "unknown", "lan": False, "rtt": None} for machine in machines}

# Seconds between probes of a machine that answers, and of one that doesn't:
# those are most of the pings, each a failing mDNS lookup and the Windows
# check. After a wake, power-off or reboot from here it's probed as often as
# an up one for PROBE_HURRY seconds, its event cutting the wait short.
PROBE_INTERVAL = 5
PROBE_DOWN_INTERVAL = 30
PROBE_HURRY = 180
probe_hurry_until = {machine: 0.0 for machine in machines}
probe_poke = {machine: threading.Event() for machine in machines}

# Machine -> the IPv4 address its LAN name last resolved to, a place to look
# for it once mDNS stops answering (see windows_reply()).
last_address = {}

# Initial TTLs: Linux and the NAS send 64, Windows 128, and a LAN hop takes
# nothing off, so a reply above 64 is Windows.
WINDOWS_TTL = range(65, 129)

# Tile name -> "idle"/"switching"/"failed" for remote switch tiles, and the
# status the host keeps of its latest run, from watch_switch(); the local one
# is read on each request.
remote_switch = {
    name: "unknown" for name, target in switchable.items() if target["hosts"]
}
remote_switch_detail = {name: None for name in remote_switch}

# Tile name -> {previous, modern, since} for switches started from here that
# haven't been seen to end: `previous` is the run before, so its result isn't
# taken for the new one's. See track_switch().
pending_switch = {}

# Remote switch tiles with a watch_switch() running; starting and ending one
# hold the lock, so a switch can't land between a watcher's last look and its
# end.
switch_watchers = set()
switch_watchers_lock = threading.Lock()


# Tile name -> "on"/"off"/"unknown" for Tailscale tiles, from watch_tailscale().
tailscale_state = {name: "unknown" for name in tailscalable}


# Tile name -> `systemctl is-active` output for remote unit tiles, from
# watch_unit(); its event wakes the watcher early after an action.
remote_unit_state = {name: "unknown" for name in remote_units}
remote_unit_poke = {name: threading.Event() for name in remote_units}


# Tile name -> {port: open?}, from watch_ports().
port_state = {
    name: {str(port): False for port in target["ports"]} for name, target in port_targets.items()
}


CGROUP_ROOT = Path("/sys/fs/cgroup")
USAGE_INTERVAL = 3

# Unit -> tile name, so services with a tile show up under its name.
tile_of_unit = {target["unit"]: name for name, target in units.items() if not target["hosts"]}

# Latest sample, replaced whole by sample_usage(); each entry is
# {unit, label, cpu, memory, tasks, read, write}.
usage = []


def supervised(target, *args):
    # An exception would otherwise end the thread for good, freezing what it
    # keeps (a tile's state, the usage table) at its last value. Logs it and
    # starts the loop again; a target that returns is done.
    while True:
        try:
            return target(*args)
        except Exception:
            traceback.print_exc()
            time.sleep(5)


def spawn(target, *args):
    threading.Thread(target=supervised, args=(target, *args), daemon=True).start()


def read_int(path):
    try:
        return int(path.read_text())
    except (OSError, ValueError):
        return 0


def read_keyed(path):
    # "key value" lines (cpu.stat, memory.stat).
    try:
        return {
            key: int(value)
            for key, value in (line.split() for line in path.read_text().splitlines())
        }
    except (OSError, ValueError):
        return {}


def read_io(path):
    # io.stat has one line per device: sum read and written bytes over them.
    read = write = 0
    try:
        lines = path.read_text().splitlines()
    except OSError:
        return 0, 0
    for line in lines:
        fields = dict(field.split("=") for field in line.split()[1:])
        read += int(fields.get("rbytes", 0))
        write += int(fields.get("wbytes", 0))
    return read, write


def service_cgroups():
    # Service cgroups under system.slice, plus all login sessions as one row.
    # A service's counters already include its children, so don't descend
    # into it; slices (system-getty.slice, ...) only group services.
    found = {}
    pending = [CGROUP_ROOT / "system.slice"]
    while pending:
        try:
            entries = list(pending.pop().iterdir())
        except OSError:
            continue
        for entry in entries:
            if entry.name.endswith(".service"):
                found[entry.name] = entry
            elif entry.name.endswith(".slice") and entry.is_dir():
                pending.append(entry)
    found["user.slice"] = CGROUP_ROOT / "user.slice"
    return found


def measure(path):
    memory = read_keyed(path / "memory.stat")
    # Like `docker stats`: page cache that can be dropped isn't the
    # service's footprint, and for a media server it would dwarf the rest.
    resident = max(read_int(path / "memory.current") - memory.get("inactive_file", 0), 0)
    read, write = read_io(path / "io.stat")
    return {
        "cpu_usec": read_keyed(path / "cpu.stat").get("usage_usec", 0),
        "memory": resident,
        "tasks": read_int(path / "pids.current"),
        "read": read,
        "write": write,
    }


def sample_usage():
    global usage
    previous = {}
    last = time.monotonic()
    while True:
        time.sleep(USAGE_INTERVAL)
        now = time.monotonic()
        elapsed = now - last
        last = now
        current = {unit: measure(path) for unit, path in service_cgroups().items()}
        rows = []
        for unit, sample in current.items():
            before = previous.get(unit)
            # A unit new since the last sample has no rate yet.
            if before is not None:
                rows.append(
                    {
                        "unit": unit,
                        "label": tile_of_unit.get(unit),
                        # Percent of one core, as in top.
                        "cpu": max(sample["cpu_usec"] - before["cpu_usec"], 0) / (elapsed * 1e4),
                        "memory": sample["memory"],
                        "tasks": sample["tasks"],
                        "read": max(sample["read"] - before["read"], 0) / elapsed,
                        "write": max(sample["write"] - before["write"], 0) / elapsed,
                    }
                )
        previous = current
        usage = rows


def memory_total():
    with open("/proc/meminfo") as file:
        return int(file.readline().split()[1]) * 1024


def ping(host):
    # {rtt (ms), ttl, address (IPv4 pinged)}, None if unanswered.
    try:
        result = subprocess.run(
            ["ping", "-c1", "-W1", host],
            capture_output=True,
            text=True,
            timeout=15,
        )
    except subprocess.TimeoutExpired:
        return None
    rtt = re.search(r"time=([\d.]+) ms", result.stdout)
    if result.returncode != 0 or not rtt:
        return None
    ttl = re.search(r"ttl=(\d+)", result.stdout)
    address = re.search(r"^PING \S+ \(([\d.]+)\)", result.stdout, re.MULTILINE)
    return {
        "rtt": float(rtt.group(1)),
        "ttl": int(ttl.group(1)) if ttl else None,
        "address": address.group(1) if address else None,
    }


def arp_addresses(mac):
    # IPv4 addresses the kernel's ARP table holds at `mac`, complete entries
    # only (flags other than 0x0).
    try:
        rows = Path("/proc/net/arp").read_text().splitlines()[1:]
    except OSError:
        return []
    return [
        fields[0]
        for fields in map(str.split, rows)
        if len(fields) >= 4 and fields[3].lower() == mac.lower() and fields[2] != "0x0"
    ]


def windows_reply(mac, last):
    # A machine booted into Windows answers no mDNS, but still pings at its
    # LAN address: one the ARP table holds at its MAC, or the one its mDNS
    # name last had. Passive on purpose: no ARP sweep, so after a restart here
    # this relies on Windows' own LAN chatter having put it in the table. The
    # MAC is checked again after the ping, since DHCP may have given an old
    # address to another device.
    for address in dict.fromkeys(arp_addresses(mac) + ([last] if last else [])):
        reply = ping(address)
        if reply and reply["ttl"] in WINDOWS_TTL and address in arp_addresses(mac):
            return reply
    return None


def probe_once(machine):
    # The LAN name first, so a machine at home costs one ping; it's often
    # also among the SSH names, in another case.
    target = machines[machine]
    lan, mac = target["lan"], target["mac"]
    others = [host for host in target["hosts"] if not lan or host.lower() != lan.lower()]
    reply = ping(lan) if lan else None
    on_lan = reply is not None
    if reply is None:
        reply = next((r for r in map(ping, others) if r is not None), None)
    if reply is None and mac:
        reply = windows_reply(mac, last_address.get(machine))
        on_lan = reply is not None
        state = "windows" if reply else "down"
    elif reply is None:
        state = "down"
    elif mac and reply["ttl"] in WINDOWS_TTL:
        state = "windows"
    else:
        state = "up"
        if on_lan and reply["address"]:
            last_address[machine] = reply["address"]
    return {"state": state, "lan": on_lan, "rtt": reply["rtt"] if reply else None}


def probe(machine):
    while True:
        probe_state[machine] = probe_once(machine)
        answering = probe_state[machine]["state"] != "down"
        hurried = time.monotonic() < probe_hurry_until[machine]
        probe_poke[machine].wait(PROBE_INTERVAL if answering or hurried else PROBE_DOWN_INTERVAL)
        probe_poke[machine].clear()


def hurry_probe(name):
    machine = machine_of.get(name)
    if machine:
        probe_hurry_until[machine] = time.monotonic() + PROBE_HURRY
        probe_poke[machine].set()


def tile_state(name):
    machine = machine_of.get(name)
    return probe_state[machine]["state"] if machine else "unknown"


def port_open(host, port):
    try:
        socket.create_connection((host, port), timeout=1).close()
        return True
    except OSError:
        return False


def watch_ports(name, target):
    # Another host's ports only while it answers pings, so a sleeping one
    # isn't asked for each port in turn; and only by its first name, the
    # tailnet one: its firewall drops the rest from the mDNS name, so trying
    # that too when nothing's open costs a timeout per port.
    host = target["hosts"][0] if target["hosts"] else "127.0.0.1"
    while True:
        state = {str(port): False for port in target["ports"]}
        if not target["hosts"] or tile_state(name) == "up":
            state = {str(port): port_open(host, port) for port in target["ports"]}
        port_state[name] = state
        time.sleep(5)


def send_magic_packet(mac):
    payload = b"\xff" * 6 + bytes.fromhex(mac.replace(":", "")) * 16
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        sock.sendto(payload, ("255.255.255.255", 9))


def shared_connection():
    # One connection per host name, shared by every call to it and kept a
    # minute past the last: the watchers poll a host that's up every 30 s, so
    # it holds one login rather than taking one per poll. Keepalives close a
    # connection whose host went away without a word (Tailscale turned off,
    # unplugged) within ~9 s, and a call caught on it falls back to a fresh
    # login by itself, inside the timeout. Sockets in the runtime directory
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
        text=True,
        timeout=timeout,
    )


def remote_any(hosts, verb, user="remote-control", timeout=20):
    # ssh exits 255 when it can't connect (or log in), anything else is the
    # forced command's own exit; only the former moves on to the next name.
    # Raises the last TimeoutExpired if every name timed out.
    result = timed_out = None
    for host in hosts:
        try:
            result = remote(host, verb, user, timeout)
        except subprocess.TimeoutExpired as error:
            timed_out = error
            continue
        if result.returncode != 255:
            return result
    if result is None:
        raise timed_out
    return result


def switch_state(show_output):
    # `systemctl show --property=ActiveState,Result --value`: two lines.
    lines = show_output.split()
    if len(lines) != 2:
        return "unknown"
    active, result = lines
    if active in ("activating", "active", "deactivating"):
        return "switching"
    if active == "failed" or result != "success":
        return "failed"
    return "idle"


def parse_switch(output):
    # (state, detail, run) from switch-status's JSON. A host not redeployed
    # since it gained switch-status still prints switch_state()'s two lines,
    # which tell neither the run nor its detail. `detail` is the status the
    # host keeps of the run, only once it's this run's.
    try:
        status = json.loads(output)
    except ValueError:
        return switch_state(output), None, None
    if not isinstance(status, dict) or "ActiveState" not in status:
        return "unknown", None, None
    last = status.get("last") if isinstance(status.get("last"), dict) else None
    # systemd unloads the unit once it's inactive, forgetting its
    # InvocationID and Result; the unit's own status still has them.
    run = status.get("InvocationID") or (last or {}).get("invocation")
    if last and last.get("invocation") != run:
        last = None
    if status["ActiveState"] in ("activating", "active", "deactivating"):
        state = "switching"
    elif status["ActiveState"] == "failed" or (last or {}).get("result") not in (None, "success"):
        state = "failed"
    else:
        state = "idle"
    return state, last, run


def begin_switch(name, before):
    # Called with what the host reported just before the start: switch-status
    # JSON, or nothing from a host that doesn't print it.
    previous = parse_switch(before)[2] if before.strip() else None
    pending_switch[name] = {
        "previous": previous,
        "modern": bool(before.strip()),
        "since": time.monotonic(),
    }


def track_switch(name, state, detail, run):
    # A switch started from here counts as switching until its run is seen:
    # `start --no-block` returns before the run begins, and until it does the
    # unit still shows the run before, idle or failed.
    pending = pending_switch.get(name)
    if pending is None:
        return state, detail
    if state == "switching" or (run is not None and run != pending["previous"]):
        pending["seen"] = True
    if state == "switching":
        return state, detail
    if pending.get("seen"):
        pending_switch.pop(name, None)
        return state, detail
    if time.monotonic() - pending["since"] < SWITCH_START_GRACE:
        return "switching", None
    pending_switch.pop(name, None)
    if not pending["modern"]:
        # No run to tell apart: a switch over between two polls looks like
        # one that never started.
        return state, detail
    return "failed", {"message": "the switch didn't start"}


def local_switch():
    if SWITCH_STATUS:
        command = [SWITCH_STATUS]
    else:
        command = ["systemctl", "show", "--property=ActiveState,Result", "--value", SWITCH_UNIT]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        return "unknown", None, None
    return parse_switch(result.stdout)


# This host's switch and unit states, which take spawning switch-status
# (several processes) and systemctl to read: shared by requests less than
# LOCAL_STATUS_TTL apart, since every open dashboard and bar polls on its own.
# An action forgets it, so the page's quick re-reads after a button see what
# it did. The lock also keeps track_switch() for this host on one thread.
LOCAL_STATUS_TTL = 3
local_status_lock = threading.Lock()
local_status_cache = {"at": None, "switch": {}, "units": {}}


def local_status():
    # ({tile: (switch state, detail)}, {tile: unit state}) for this host.
    with local_status_lock:
        cached = local_status_cache
        if cached["at"] is not None and time.monotonic() - cached["at"] < LOCAL_STATUS_TTL:
            return cached["switch"], cached["units"]
        switch = {}
        local = [name for name, target in switchable.items() if not target["hosts"]]
        if local:
            reported = local_switch()
            for name in local:
                switch[name] = track_switch(name, *reported)
        unit_states = {}
        if local_units:
            names = list(local_units)
            # One state per line, in argument order; non-zero exit when any
            # unit is inactive, which is not an error here.
            result = subprocess.run(
                ["systemctl", "is-active", *(local_units[name] for name in names)],
                capture_output=True,
                text=True,
            )
            unit_states = dict(zip(names, result.stdout.split()))
        cached.update(at=time.monotonic(), switch=switch, units=unit_states)
        return switch, unit_states


def forget_local_status():
    with local_status_lock:
        local_status_cache["at"] = None


def forgetting_local_status(method):
    def wrapper(self):
        try:
            method(self)
        finally:
            forget_local_status()

    return wrapper


def watch_switch(name):
    # Polled over SSH only while a switch started from here hasn't been seen
    # to end, and from startup until the host first answers, rather than on
    # every status request: each poll is a login. Only while the host answers
    # pings, so one that's off costs nothing.
    target = switchable[name]
    while True:
        answered = False
        if tile_state(name) == "up":
            try:
                result = remote_any(target["hosts"], "switch-status", target["user"])
                if result.returncode == 0:
                    answered = True
                    state, detail = track_switch(name, *parse_switch(result.stdout))
                    remote_switch[name] = state
                    remote_switch_detail[name] = detail
            except subprocess.TimeoutExpired:
                pass
        with switch_watchers_lock:
            if answered and remote_switch[name] != "switching" and name not in pending_switch:
                switch_watchers.discard(name)
                collect_tags()
                return
        time.sleep(10 if answered else 30)


def collect_tags():
    # The switch has exported its generation tag by now; tags.nix publishes
    # it. Also runs when a watcher started at startup first gets an answer,
    # which costs one needless collection.
    unit = os.environ.get("SVCCTL_TAG_COLLECT")
    if unit:
        subprocess.run(["systemctl", "start", "--no-block", unit], capture_output=True)


def start_switch_watch(name):
    with switch_watchers_lock:
        if name in switch_watchers:
            return
        switch_watchers.add(name)
    spawn(watch_switch, name)


def tailscale_backend(status_output):
    try:
        backend = json.loads(status_output)["BackendState"]
    except (ValueError, KeyError, TypeError):
        return "unknown"
    # Anything but Running (Stopped, NeedsLogin, ...) is off as far as the
    # button goes.
    return "on" if backend == "Running" else "off"


def watch_tailscale(name):
    # One login per poll, so only while the host answers pings; it can also be
    # toggled from its own desktop, which this is the only way to notice.
    while True:
        if tile_state(name) == "up":
            try:
                result = remote_any(
                    tailscalable[name]["hosts"], "tailscale-status", tailscalable[name]["user"]
                )
                if result.returncode == 0:
                    tailscale_state[name] = tailscale_backend(result.stdout)
            except subprocess.TimeoutExpired:
                pass
        else:
            tailscale_state[name] = "unknown"
        time.sleep(30)


def watch_unit(name):
    # One login per poll, so only while the host answers pings: often while
    # the unit is changing state (Pluto takes minutes to start), rarely once
    # it's settled. It can also be started there by hand.
    target = remote_units[name]
    while True:
        if tile_state(name) == "up":
            try:
                result = remote_any(target["hosts"], f"status {target['unit']}", target["user"])
                if result.returncode == 0 and result.stdout.strip():
                    remote_unit_state[name] = result.stdout.strip()
            except subprocess.TimeoutExpired:
                pass
        else:
            remote_unit_state[name] = "unknown"
        settling = remote_unit_state[name] in ("activating", "deactivating", "reloading")
        remote_unit_poke[name].wait(5 if settling else 30)
        remote_unit_poke[name].clear()


def answering_errors(method):
    # An unexpected error would otherwise drop the connection without a
    # reply, which nginx turns into a 502 that says nothing; logged here, and
    # a 500 when nothing was sent yet.
    def wrapper(self):
        try:
            method(self)
        except Exception:
            traceback.print_exc()
            if not getattr(self, "replied", False):
                self.reply(500, {"error": "internal error; svcctl's journal has it"})

    return wrapper


def config_request(name, token=None, *, rebase=False):
    target = switchable.get(name)
    if target is None:
        return 404, {"error": "Unknown host"}
    if token is not None and not re.fullmatch("[a-f0-9]{64}", token):
        return 400, {"error": "Invalid config confirmation"}
    action = "config-rebase" if rebase else "config-push"
    command = "config-status" if token is None else f"{action} {token}"
    try:
        if target["hosts"]:
            if not ssh_key:
                return 503, {"error": "No SSH key configured"}
            result = remote_any(target["hosts"], command, target["user"], timeout=52)
            if result.returncode:
                return 502, {"error": "Host unavailable or missing config support. Check remote-control."}
            body = json.loads(result.stdout)
        else:
            body = config_push.request(command)
        if not isinstance(body, dict) or not ({"token", "pushed", "rebased", "error"} & body.keys()):
            raise ValueError
        return (409 if "error" in body else 200), body
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return 502, {"error": "Config request unconfirmed. Check the remote before retrying."}


def session_request(name, selection=None):
    target = switchable.get(name)
    if target is None:
        return 404, {"error": "Unknown host"}
    if selection is not None and not agent_sessions.SESSION.fullmatch(selection):
        return 400, {"error": "Invalid session"}
    command = "sessions" if selection is None else "session-ticket " + selection
    try:
        if target["hosts"]:
            if not ssh_key:
                return 503, {"error": "No SSH key configured"}
            result = remote_any(target["hosts"], command, target["user"], timeout=20)
            if result.returncode:
                raise ValueError
            body = json.loads(result.stdout)
        else:
            body = agent_sessions.request(command)
        if not isinstance(body, dict) or "error" in body:
            raise ValueError
        if selection is not None:
            if not agent_sessions.TICKET.fullmatch(str(body.get("ticket"))):
                raise ValueError
            return 200, {"ticket": body["ticket"]}
        if not isinstance(body.get("sessions"), list) or not isinstance(body.get("services"), dict):
            raise ValueError
        return 200, body
    except (TimeoutError, subprocess.TimeoutExpired):
        return 504, {"error": "Session discovery timed out. Refresh to retry."}
    except (ValueError, OSError):
        return 502, {"error": "Session helper unavailable. Check ai-resume and the host services."}


def process_request(name, action=None):
    target = switchable.get(name)
    if target is None:
        return 404, {"error": "Unknown host"}
    if action is not None and not re.fullmatch(r"(TERM|KILL) [1-9][0-9]{0,6} [a-f0-9]{64}", action):
        return 400, {"error": "Invalid process action"}
    try:
        if target["hosts"]:
            if not ssh_key:
                return 503, {"error": "No SSH key configured"}
            verb = "processes" if action is None else "process-signal " + action
            result = remote_any(target["hosts"], verb, target["user"], timeout=10)
            if result.returncode:
                return 502, {"error": "Host unavailable or missing process support. Check remote-control."}
            body = json.loads(result.stdout)
        elif action is None:
            body = processes.snapshot()
        else:
            body = processes.request_signal(action.split())
        if not isinstance(body, dict) or not ({"processes", "sent", "error"} & body.keys()):
            raise ValueError
        return (409 if "error" in body else 200), body
    except (TimeoutError, subprocess.TimeoutExpired):
        return 504, {"error": "Host timed out. Refresh before retrying."}
    except (ValueError, OSError):
        return 502, {"error": "Process helper unavailable. Check the host configuration."}


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, body=None):
        self.replied = True
        # The access line only has the status; the cause is in the body.
        if status >= 500 and body and "error" in body:
            sys.stderr.write("%s\n" % body["error"])
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def guarded(self):
        # Browsers only send a custom header cross-origin after a CORS
        # preflight, which this server never approves, so requiring it keeps
        # other websites from driving the API through a visitor's browser.
        if self.headers.get("X-Svcctl") != "1":
            self.reply(403, {"error": "missing X-Svcctl header"})
            return False
        return True

    def host_action(self, target, verb, local_command):
        # Runs `local_command` here when the target's `hosts` is empty, else
        # `verb` over SSH on the first of them that connects. Replies, and
        # returns the finished process if it worked, None otherwise.
        hosts = target["hosts"]
        if hosts and not ssh_key:
            self.reply(404)
            return None
        try:
            if hosts:
                result = remote_any(hosts, verb, target["user"])
            else:
                result = subprocess.run(local_command, capture_output=True, text=True)
        except subprocess.TimeoutExpired:
            self.reply(504, {"error": "ssh timed out"})
            return None
        if result.returncode != 0:
            self.reply(500, {"error": result.stderr.strip()})
            return None
        self.reply(202, {"ok": True})
        return result

    @answering_errors
    def do_GET(self):
        # Read-only and open without the header, as the host pages' API
        # always was: the pages and the bar fetch it plainly.
        if self.path.startswith("/api/hosts/"):
            return self.reply(*host_pages.get(self.path))
        if not self.guarded():
            return
        prefix = "/api/svc/sessions/summary/"
        if self.path.startswith(prefix):
            status, body = session_request(unquote(self.path[len(prefix):]))
            if status != 200:
                return self.reply(status, body)
            return self.reply(200, {
                state: sum(row.get("state") == state for row in body["sessions"])
                for state in ("working", "waiting", "running")
            })
        prefix = "/api/svc/sessions/"
        if self.path.startswith(prefix):
            return self.reply(*session_request(unquote(self.path[len(prefix):])))
        prefix = "/api/svc/config/"
        if self.path.startswith(prefix):
            return self.reply(*config_request(unquote(self.path[len(prefix):])))
        prefix = "/api/svc/processes/"
        if self.path.startswith(prefix):
            return self.reply(*process_request(unquote(self.path[len(prefix):])))
        prefix = "/api/svc/switch-log/"
        if self.path.startswith(prefix):
            name = unquote(self.path[len(prefix):])
            if name not in switchable:
                return self.reply(404)
            target = switchable[name]
            try:
                if target["hosts"]:
                    if not ssh_key:
                        return self.reply(503, {"error": "no SSH key"})
                    result = remote_any(target["hosts"], "switch-log", target["user"])
                else:
                    result = subprocess.run(
                        ["journalctl", "--quiet", "--no-pager", "--boot",
                         *(f"--unit={unit}" for unit in SWITCH_ACTIONS.values()),
                         "--lines=300", "--output=short-iso"],
                        capture_output=True, timeout=15,
                    )
                if result.returncode:
                    error = result.stderr
                    if isinstance(error, bytes):
                        error = error.decode("utf-8", errors="replace")
                    return self.reply(502, {"error": error.strip() or "Switch output unavailable"})
                output = result.stdout
                if isinstance(output, str):
                    output = output.encode("utf-8")
                limit = 256 * 1024
                return self.reply(200, {
                    "output": output[-limit:].decode("utf-8", errors="replace"),
                    "fetched_at": time.time(), "truncated": len(output) > limit,
                })
            except subprocess.TimeoutExpired:
                return self.reply(504, {"error": "Switch output request timed out"})
        if self.path == "/api/svc/usage":
            return self.reply(
                200, {"cores": os.cpu_count(), "memory_total": memory_total(), "services": usage}
            )
        if self.path == "/api/svc/tiles":
            return self.reply(200, tile_list)
        if self.path != "/api/svc/status":
            return self.reply(404)
        states = {name: tile_state(name) for name in machine_of}
        # This host is up for as long as it's answering.
        states.update(
            (name, "up") for name, target in rebootable.items() if not target["hosts"]
        )
        switch = dict(remote_switch)
        switch_detail = dict(remote_switch_detail)
        local_switches, local_states = local_status()
        for name, (state, detail) in local_switches.items():
            switch[name], switch_detail[name] = state, detail
        states.update(local_states)
        # A remote unit's state while its host is up; "down" otherwise.
        states.update(
            (name, state)
            for name, state in remote_unit_state.items()
            if tile_state(name) == "up"
        )
        self.reply(
            200,
            {
                "tiles": states,
                "switch": switch,
                "switch_detail": switch_detail,
                "tailscale": tailscale_state,
                "ping": {name: probe_state[machine]["rtt"] for name, machine in machine_of.items()},
                # Wake tiles: whether the machine answers on the LAN, where
                # wake and power-off reach it; up only over the tailnet, it's
                # away and the button can't act on it.
                "lan": {name: probe_state[machine_of[name]]["lan"] for name in wakeable},
                "ports": port_state,
            },
        )

    @answering_errors
    @forgetting_local_status
    def do_POST(self):
        if not self.guarded():
            return
        parts = self.path.strip("/").split("/")
        if len(parts) == 6 and parts[:3] == ["api", "svc", "sessions"]:
            return self.reply(*session_request(unquote(parts[3]), " ".join(parts[4:])))
        if len(parts) == 6 and parts[:3] == ["api", "svc", "config"] and parts[4] == "rebase":
            return self.reply(*config_request(unquote(parts[3]), parts[5], rebase=True))
        if len(parts) == 5 and parts[:3] == ["api", "svc", "config"]:
            return self.reply(*config_request(unquote(parts[3]), parts[4]))
        if len(parts) == 7 and parts[:3] == ["api", "svc", "processes"]:
            return self.reply(*process_request(unquote(parts[3]), " ".join(parts[4:])))
        if len(parts) != 4 or parts[:2] != ["api", "svc"]:
            return self.reply(404)
        action, name = parts[2], unquote(parts[3])
        if action == "wake" and name in wakeable:
            send_magic_packet(wakeable[name]["mac"])
            hurry_probe(name)
            return self.reply(202, {"ok": True})
        if action == "poweroff" and wakeable.get(name, {}).get("poweroff") and ssh_key:
            try:
                result = remote(wakeable[name]["host"], "poweroff", wakeable[name]["user"])
            except subprocess.TimeoutExpired:
                return self.reply(504, {"error": "ssh timed out"})
            if result.returncode != 0:
                return self.reply(500, {"error": result.stderr.strip()})
            hurry_probe(name)
            return self.reply(202, {"ok": True})
        if action == "reboot" and name in rebootable:
            # --no-block so the reply makes it back through nginx before
            # shutdown stops it; polkit allows ignoring inhibitors.
            if self.host_action(
                rebootable[name],
                "reboot",
                ["systemctl", "--no-block", "--check-inhibitors=no", "reboot"],
            ):
                hurry_probe(name)
            return
        if action in SWITCH_ACTIONS and name in switchable:
            target = switchable[name]
            # The remote verb prints the status before the start itself.
            before = ""
            if not target["hosts"] and SWITCH_STATUS:
                before = subprocess.run([SWITCH_STATUS], capture_output=True, text=True).stdout
            started = self.host_action(
                target, action, ["systemctl", "--no-block", "start", SWITCH_ACTIONS[action]]
            )
            if started:
                begin_switch(name, started.stdout if target["hosts"] else before)
                if target["hosts"]:
                    remote_switch[name] = "switching"
                    remote_switch_detail[name] = None
                    start_switch_watch(name)
            return
        if action in ("tailscale-on", "tailscale-off") and name in tailscalable:
            if self.host_action(tailscalable[name], action, None):
                # The next poll confirms it, but the page wants it sooner.
                tailscale_state[name] = "on" if action == "tailscale-on" else "off"
            return
        if action not in ACTIONS or name not in units:
            return self.reply(404)
        if name in remote_units:
            target = remote_units[name]
            if self.host_action(target, f"{action} {target['unit']}", None):
                # The watcher confirms it, but the page wants it sooner.
                remote_unit_state[name] = "deactivating" if action == "stop" else "activating"
                remote_unit_poke[name].set()
            return
        # --no-block: slow stops (Minecraft saving the world) would otherwise
        # hold the request open; the page polls the state instead.
        result = subprocess.run(
            ["systemctl", "--no-block", action, local_units[name]],
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            return self.reply(500, {"error": result.stderr.strip()})
        self.reply(202, {"ok": True})

    def log_message(self, format, *args):
        sys.stderr.write("%s\n" % (format % args))

    def address_string(self):
        return str(self.client_address[0]) if self.client_address else "unix"


# The first descriptor systemd passes (sd_listen_fds(3)).
LISTEN_FDS_START = 3


def make_server(listen):
    if listen != "socket":
        return ThreadingHTTPServer(("127.0.0.1", int(listen)), Handler)
    if os.environ.get("LISTEN_PID") != str(os.getpid()) or os.environ.get("LISTEN_FDS") != "1":
        sys.exit("svcctl: started with `socket`, but systemd passed no socket")
    server = ThreadingHTTPServer(None, Handler, bind_and_activate=False)
    server.socket.close()
    server.socket = socket.socket(fileno=LISTEN_FDS_START)
    return server


if "pages" in config:
    state_directory = Path(os.environ["STATE_DIRECTORY"])
    host_pages.configure(
        config["pages"],
        state_directory,
        Path(os.environ.get("RUNTIME_DIRECTORY", state_directory)),
        remote_any if ssh_key else None,
        os.environ.get("SVCCTL_SNMP_CONF"),
    )
    host_pages.start(spawn)
spawn(sample_usage)
for machine in machines:
    spawn(probe, machine)
for name, target in port_targets.items():
    spawn(watch_ports, name, target)
if ssh_key:
    for name in remote_switch:
        start_switch_watch(name)
    for name in tailscalable:
        spawn(watch_tailscale, name)
    for name in remote_units:
        spawn(watch_unit, name)
make_server(listen).serve_forever()
