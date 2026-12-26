"""One bounded, read-only host snapshot. Keep independent probes available on partial failure."""

import json
from pathlib import Path
import subprocess
import sys


def probe(*args, lines=False):
    try:
        result = subprocess.run(args, capture_output=True, text=True, timeout=4)
        if lines:
            # is-active exits nonzero for inactive services.
            return result.stdout.splitlines()
        if result.returncode == 0:
            return json.loads(result.stdout)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        pass
    return [] if lines else None


def generation():
    # A temporary activation can differ from the default profile.
    profile = Path("/nix/var/nix/profiles/system")
    try:
        if profile.samefile("/run/current-system"):
            return int(profile.readlink().name.removeprefix("system-").removesuffix("-link"))
    except (ValueError, OSError):
        pass
    return None


def snapshot(config):
    units = config["units"]
    states = probe(config["systemctl"], "is-active", *units, lines=True) if units else []
    switch = probe(config["switchStatus"]) if config["switchStatus"] else None
    tailscale = probe(config["tailscale"], "status", "--json", "--peers=false") if config["tailscale"] else None
    return {
        "capabilities": config["capabilities"],
        "uptime": int(float(Path("/proc/uptime").read_text().split()[0])),
        "generation": generation(),
        "units": dict(zip(units, states)) if len(states) == len(units) else {},
        "switch": switch,
        "tailscale": (tailscale or {}).get("BackendState"),
    }


if __name__ == "__main__":
    print(json.dumps(snapshot(json.loads(Path(sys.argv[1]).read_text()))))
