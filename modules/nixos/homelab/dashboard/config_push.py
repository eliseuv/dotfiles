"""Compare, rebase and publish the host checkout as its primary user."""

import fcntl
import hashlib
import json
import os
import re
import socket
import subprocess
import sys
from pathlib import Path

SOCKET = "/run/dashboard-config.sock"
MASTER = "refs/heads/master"


# Network is tested before authentication and rejection: a failed connection
# or refused key also ends in "failed to push some refs".
NETWORK = re.compile(
    rb"could not resolve|timed out|connection (refused|closed|reset)"
    rb"|network is unreachable|no route to host",
    re.IGNORECASE,
)
AUTH = re.compile(
    rb"permission denied|authentication failed|host key verification failed"
    rb"|permission to .* denied|read-only|publickey",
    re.IGNORECASE,
)
REJECTED = re.compile(rb"rejected|non-fast-forward|failed to update ref", re.IGNORECASE)


def git(*args, timeout=12):
    try:
        return subprocess.run(
            ["git", *args],
            check=True,
            capture_output=True,
            timeout=timeout,
        ).stdout
    except subprocess.CalledProcessError as exc:
        # Git's raw diagnostics can include credentials in URLs.
        if NETWORK.search(exc.stderr):
            raise ValueError(
                "Network failure reaching GitHub. Retry when the host is online."
            ) from exc
        if AUTH.search(exc.stderr):
            raise ValueError(
                "GitHub refused this host's deploy key. Check that it is "
                "registered with write access (README, deploy keys)."
            ) from exc
        if REJECTED.search(exc.stderr):
            raise ValueError(
                "Origin rejected the push. Check the remote again."
            ) from exc
        raise ValueError(
            f"Git {args[0]} failed. Check the checkout and origin on this host."
        ) from exc
    except subprocess.TimeoutExpired as exc:
        raise ValueError(
            f"Git {args[0]} timed out. Check the network and retry."
        ) from exc


def edits(*revisions):
    return git("diff", "--binary", "--no-ext-diff", "--no-textconv", *revisions, "--")


def operation_in_progress():
    return any(
        Path(git("rev-parse", "--git-path", marker).decode().strip()).exists()
        for marker in (
            "MERGE_HEAD",
            "CHERRY_PICK_HEAD",
            "REVERT_HEAD",
            "sequencer",
            "rebase-merge",
            "rebase-apply",
        )
    )


def rebase_blocked(branch, behind, changed):
    if branch != "master":
        return "Check out master on the host first."
    if not behind:
        return "Local master already contains origin/master."
    if operation_in_progress():
        return "Finish the current Git operation first."
    # Staged edits can cancel unstaged edits in the combined diff against HEAD.
    if changed or git("status", "--porcelain", "--untracked-files=no"):
        return "Commit or stash tracked edits on the host before rebasing."
    return ""


def compare(host, *, history=False):
    urls = git("remote", "get-url", "--push", "--all", "origin").decode().splitlines()
    if len(urls) != 1:
        raise ValueError("Expected one push destination for origin.")
    destination = urls[0]
    # Read this public repo without prompting the SSH agent on page load.
    source = (
        "https://github.com/eliseuv/dotfiles.git"
        if destination == "git@github.com:eliseuv/dotfiles.git"
        else destination
    )
    prefix = f"refs/tags/{host}-"
    # History needs peeled targets for annotated tags. Push checks only need
    # the selected host's tag object IDs.
    if history:
        refs = git("ls-remote", "--", source, MASTER, "refs/tags/*")
    else:
        refs = git("ls-remote", "--refs", "--", source, MASTER, prefix + "*")
    remote = {
        ref: sha
        for sha, ref in (
            line.split("\t", 1)
            for line in refs.decode(errors="replace").split("\n")
            if line
        )
    }
    if MASTER not in remote:
        raise ValueError("Origin has no master branch.")
    upstream = remote[MASTER]
    # Fetch missing history without moving the checkout or any tracking ref.
    if subprocess.run(
        ["git", "cat-file", "-e", upstream], check=False, capture_output=True
    ).returncode:
        git("fetch", "--no-tags", "--no-write-fetch-head", "--", source, MASTER)

    local = git("rev-parse", "--verify", MASTER).decode().strip()
    ahead, behind = map(
        int, git("rev-list", "--left-right", "--count", f"{local}...{upstream}").split()
    )
    branch = git("rev-parse", "--abbrev-ref", "HEAD").decode().strip()
    diff = edits("HEAD")
    files = (
        git("diff", "--name-only", "-z", "HEAD", "--")
        .decode(errors="replace")
        .split("\0")[:-1]
    )
    changed = len(files)
    tags = {}
    conflicts = []
    lines = git(
        "for-each-ref",
        "--merged=" + local,
        "--format=%(objectname) %(refname)",
        prefix + "*",
    )
    for line in lines.decode().splitlines():
        sha, ref = line.split()
        if not re.fullmatch("[0-9]+", ref.removeprefix(prefix)):
            continue
        if ref not in remote:
            tags[ref] = sha
        elif remote[ref] != sha:
            conflicts.append(ref.removeprefix("refs/tags/"))

    blocked = ""
    if branch != "master":
        blocked = "Check out master on the host first."
    elif behind:
        blocked = (
            "Local master has diverged. Reconcile it first."
            if ahead
            else "Local master is behind. Update it first."
        )
    elif conflicts:
        blocked = "Conflicting generation tags: " + ", ".join(conflicts)
    elif not (ahead or changed or tags):
        blocked = "Nothing to push."
    report = {
        "local": local,
        "remote": upstream,
        "ahead": ahead,
        "behind": behind,
        "branch": branch,
        "changed": changed,
        "files": files[:20],
        "tags": [ref.removeprefix("refs/tags/") for ref in tags],
        "blocked": blocked,
        "rebase_blocked": rebase_blocked(branch, behind, changed),
    }
    identity = json.dumps([destination, report, tags], sort_keys=True).encode()
    report["token"] = hashlib.sha256(identity + diff).hexdigest()
    # Display-only history must not affect push confirmations.
    if history:
        try:
            report["tree"] = commit_tree(local, upstream, running_commit(), remote)
        except ValueError:
            report["tree"] = None
    return report, tags, hashlib.sha256(diff).digest()


def publish(host, token, *, check_idle):
    report, tags, expected_edits = compare(host)
    if report["token"] != token:
        raise ValueError(
            "Checkout or remote changed. Check the remote again before pushing."
        )
    if report["blocked"]:
        raise ValueError(report["blocked"])
    check_idle()
    revision = report["local"]
    if report["changed"]:
        if operation_in_progress():
            raise ValueError("Finish the current Git operation first.")
        git(
            "commit",
            "--quiet",
            "--no-verify",
            "--all",
            "-m",
            f"wip: tracked edits at dashboard push on {host}",
        )
        revision = git("rev-parse", "--verify", MASTER).decode().strip()
        # A concurrent editor or commit must never expand what was confirmed.
        parent = git("rev-parse", revision + "^").decode().strip()
        if (
            parent != report["local"]
            or hashlib.sha256(edits(parent, revision)).digest() != expected_edits
        ):
            raise ValueError(
                "Checkout changed during the WIP commit. Review local master before pushing."
            )
    try:
        git(
            "push",
            "--atomic",
            "--no-follow-tags",
            # The pinned repository, over the deploy key; "origin" only where
            # none is configured (tests).
            os.environ.get("DOTFILES_PUSH_URL", "origin"),
            f"{revision}:{MASTER}",
            *(f"{sha}:{ref}" for ref, sha in tags.items()),
            timeout=25,
        )
    except ValueError as exc:
        if report["changed"]:
            raise ValueError(f"WIP {revision[:8]} committed locally. {exc}") from exc
        raise
    return {"pushed": revision, "tags": report["tags"]}


def rebase(host, token):
    report = compare(host)[0]
    if report["token"] != token:
        raise ValueError("Checkout or remote changed. Check the remote again.")
    if report["rebase_blocked"]:
        raise ValueError(report["rebase_blocked"])
    ensure_idle()
    if (
        git("symbolic-ref", "HEAD").decode().strip() != MASTER
        or git("rev-parse", "HEAD").decode().strip() != report["local"]
    ):
        raise ValueError("Checkout changed. Check the remote again.")
    # Use the exact tip checked above. The local tracking ref may be stale.
    try:
        git("rebase", "--no-autostash", "--no-update-refs", report["remote"])
    except ValueError as exc:
        try:
            conflicts = git("diff", "--name-only", "--diff-filter=U", "-z")
        except ValueError:
            conflicts = b""
        try:
            git("rebase", "--abort")
        except ValueError:
            raise ValueError(
                "Rebase failed. Check Git status on the host before retrying."
            ) from exc
        files = conflicts.decode(errors="replace").strip("\0").split("\0")
        reason = " Conflicts in " + ", ".join(files[:10]) + "." if conflicts else ""
        raise ValueError("Rebase aborted." + reason) from exc
    return {"rebased": git("rev-parse", "--verify", MASTER).decode().strip()}


def request(command):
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(48)
        client.connect(SOCKET)
        client.sendall((command + "\n").encode())
        with client.makefile() as stream:
            return json.loads(stream.readline())


def running_commit():
    try:
        system = Path("/run/current-system").resolve(strict=True)
        key = system.name.split("-", 1)[0]
        revision = (Path("/var/lib/dotfiles-revisions") / key).read_text().strip()
        rev = revision.removesuffix("-dirty")
        return rev if re.fullmatch("[0-9a-f]{40}", rev) else None
    except (OSError, UnicodeError):
        return None


def generation_tags(remote_refs):
    targets = {}
    lines = git(
        "for-each-ref", "--format=%(refname) %(objectname) %(*objectname)", "refs/tags"
    )
    for line in lines.decode(errors="replace").splitlines():
        ref, sha, peeled = line.split(" ", 2)
        targets[ref] = peeled or sha
    for ref, sha in remote_refs.items():
        if ref.startswith("refs/tags/") and not ref.endswith("^{}"):
            targets[ref] = remote_refs.get(ref + "^{}", sha)

    tags = {}
    latest = {}
    for ref, sha in sorted(targets.items()):
        match = re.fullmatch(r"refs/tags/([A-Za-z0-9][A-Za-z0-9.-]*)-([0-9]+)", ref)
        if not match:
            continue
        host, number = match.groups()
        tags.setdefault(sha, []).append(f"{host}-{number}")
        if host not in latest or int(number) > latest[host][0]:
            latest[host] = (int(number), sha)
    return tags, {sha for _, sha in latest.values()}


def commit_tree(local, remote, running, remote_refs):
    # Children precede parents, so each commit inherits all tips that reach it.
    # Group by reachability even for merges, without repeating shared commits.
    reach = {local: 1}
    reach[remote] = reach.get(remote, 0) | 2
    groups = {1: [], 2: [], 3: []}
    lines = git("rev-list", "--topo-order", "--parents", local, remote)
    for line in lines.decode().splitlines():
        rev, *parents = line.split()
        side = reach[rev]
        groups[side].append(rev)
        for parent in parents:
            reach[parent] = reach.get(parent, 0) | side

    tags, pinned = generation_tags(remote_refs)
    if running:
        pinned.add(running)
    # Another checkout may pin a commit hidden by this host's display limit.
    # Send topology to the coordinator, but only subjects for visible commits.
    tree = {"graph": {"ancestry": lines.decode().splitlines(), "tags": tags, "extra": sorted(pinned - reach.keys())}}
    selected = []
    for side, name in ((1, "local"), (2, "remote"), (3, "shared")):
        commits = groups[side]
        positions = [i for i, sha in enumerate(commits) if i < 4 or sha in pinned]
        visible = [commits[i] for i in positions]
        tree[name] = {"commits": visible, "count": len(commits), "positions": positions}
        selected.extend(visible)

    tree["tags"] = {sha: tags[sha] for sha in selected if sha in tags}
    subjects = git("log", "--no-walk", "--format=%H%x00%s", *selected, "--")
    tree["subjects"] = {}
    for line in subjects.decode(errors="replace").rstrip("\n").split("\n"):
        rev, subject = line.split("\0", 1)
        tree["subjects"][rev] = subject[:160]
    tree["running"] = running
    return tree


def serve(host, command):
    if command == "config-status":
        return compare(host, history=True)[0]
    match = re.fullmatch(r"config-(push|rebase) ([0-9a-f]{64})", command)
    if not match:
        raise ValueError("Invalid config action.")
    action, token = match.groups()
    if action == "push":
        if "DOTFILES_PUSH_URL" not in os.environ:
            raise ValueError(
                "No deploy key is configured on this host. See the README."
            )
        if not os.access(os.environ.get("DOTFILES_PUSH_KEY", ""), os.R_OK):
            raise ValueError("This host's deploy key is missing or unreadable.")
    # Serialize Git actions and the switch's initial checkout changes.
    lock = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if action == "rebase":
            return rebase(host, token)
        return publish(host, token, check_idle=ensure_idle)
    except BlockingIOError as exc:
        raise ValueError("Another config operation is in progress.") from exc
    finally:
        os.close(lock)


def ensure_idle():
    # Oneshot units spend the whole switch in "activating".
    registry = Path(os.environ.get("SWITCH_REGISTRY", Path(__file__).with_name("switches.json")))
    units = [op["unit"] + ".service" for op in json.loads(registry.read_text()).values()]
    state = subprocess.run(
        ["systemctl", "show", "--property=ActiveState", "--value", *units],
        check=False,
        capture_output=True,
        timeout=4,
    )
    states = state.stdout.split()
    if (
        state.returncode
        or len(states) != len(units)
        or any(s not in (b"inactive", b"failed") for s in states)
    ):
        raise ValueError(
            "Cannot change the checkout while a switch is active or its state is unavailable."
        )


if __name__ == "__main__":
    try:
        if sys.argv[1] == "serve":
            # Never the personal agent or SSH config. Without a deploy key
            # the push is refused and ssh is replaced by a failing command.
            os.environ.update(
                GIT_SSH_COMMAND=os.environ.get("DOTFILES_PUSH_SSH", "false"),
                GIT_TERMINAL_PROMPT="0",
            )
            os.environ.pop("SSH_AUTH_SOCK", None)
            result = serve(sys.argv[2], sys.stdin.readline(128).rstrip("\n"))
        else:
            result = request(sys.argv[1])
    except ValueError as error:
        result = {"error": str(error)}
    except (OSError, subprocess.TimeoutExpired):
        result = {
            "error": "Config operation unavailable or timed out. Refresh before retrying."
        }
    print(json.dumps(result))
