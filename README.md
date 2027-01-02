# evf's dotfiles

This repository contains my personal NixOS and Home Manager configuration, managed with **Nix Flakes**.

## Hosts

- **GLaDOS**: Main Workstation
- **wheatley**: Headless Server
- **tardis**: Laptop
- **chell**: Wife's Workstation
- **rattmann**: Old Laptop

## Features

- **OS**: NixOS unstable (a host can follow stable with `my.host.channel`)
- **Home Environment**: standalone Home Manager, driven by the same host spec as NixOS
- **Shells**: nushell and zsh, switched with [`shell-toggle`](#shells)
- **Zellij**: edit the rows in `show_metrics` in [zellij-metrics.sh](modules/home/core/shell/multiplexer/zellij-metrics.sh) to select and order header metrics. Each reader prints an integer for the thresholds, optionally followed by the text to show instead, or nothing when unavailable.
- **Web Terminal**: `ttyd` for browser-based terminal access on headless nodes
- **Secrets**: [sops-nix](https://github.com/Mic92/sops-nix)
- **Editor**: Neovim
- **Wi-Fi**: click the Waybar network widget to toggle Wi-Fi, scan, connect, or disconnect; new secured networks prompt for a password
- **Agent usage**: click the Waybar widget for Claude and Codex usage, reset times, and refresh
- **Agent instructions**: the shared working agreement deploys to Claude and Codex for `evf` only
- **Flake updates**: click the Waybar update widget to review pending inputs, check now, or open the upgrade terminal
- **Helper Tools**: `nh`, `just`
- **Drive**: `drive put|get|ls|link` moves files to and from the NAS drive on wheatley, over the tailnet or at home. It reads the share ID, which is a secret, from the `drive/share` user secret where the host can decrypt user secrets, otherwise from `~/.config/drive/share`
- **Background notifications**: `ntfy-watch` sends an ntfy notification when a process exits or a condition becomes true, after the shell or agent that started it is gone; the `ntfy-watch` agent skill drives it
- **Browser sessions**: `snss` reads and safely edits Brave's open tabs and windows; the `snss` agent skill drives it
- **Codex Remote Control**: private service socket and [app pairing helper](docs/codex-remote-control.md)
- **Homelab Dashboard**: Wheatley's dashboard wakes, powers off, restarts, switches and opens terminals on the other hosts ([svcctl](docs/svcctl.md))
- **Home automation**: Home Assistant on Wheatley, for the LAN and tailnet only ([Home Assistant](#home-assistant))
- **Other Inputs**: `spicetify-nix`, `yt-x`, `catppuccin`, `nix-minecraft`

## Structure

Every host is a directory under `hosts/`, and what it runs is set by `my.*`
options in its spec rather than by import lists. All modules are imported
everywhere and switch themselves on from those options.

- `flake.nix`: Inputs; outputs come from `lib/`.
- `lib/default.nix`: Builds `nixosConfigurations` and `homeConfigurations`
  (`<user>@<host>` for each of the host's `my.host.users`) from `hosts/`.
- `hosts/<host>/`:
  - `default.nix`: The host spec. Sets only `my.*` options, and is read by
    both the NixOS and the Home Manager evaluation, so a feature is enabled
    once for both (e.g. `my.desktop.hyprland.enable` turns on the session and
    the user's Hyprland config).
  - `hardware.nix`: Generated hardware configuration.
  - `system.nix`, `home.nix` (optional): Host-specific settings with no
    option, e.g. extra disks.
  - wheatley's `services/` holds its homelab services.
- `users/<user>.nix`: Who each user is (`my.users.<user>`: git identity,
  uid). Accounts are created on the hosts that list them.
- `modules/shared/`: Declarations of every `my.*` option, part of both
  evaluations. Read them for what a host can set.
- `modules/nixos/`, `modules/home/`: NixOS and Home Manager modules, grouped
  by feature (`core/` is always on, `desktop/`, `apps/`, `homelab/`, ...).
  Every `.nix` file is imported; helpers that aren't modules are named
  `_*.nix`.
- `pkgs/<name>/default.nix`: Packaging for local homebrew projects that
  live in their own repo (e.g. `~/Services/ledger`), fetched from the
  commit pinned in `pkgs/<name>/pin.json`. See "Deploying Local Services"
  below.
- `secrets/`: Encrypted secrets (sops-nix, age): `user.yaml` for home-manager, one file per host for system secrets.
- `modules/{nixos,home}/patches/<id>.nix`: Temporary workarounds for
  upstream breakage, one per file, each registering `my.patches.<id>` (why,
  upstream links, when to remove it). [`PATCHES.md`](PATCHES.md) is the
  generated index.

### Adding things

- **A host**: create `hosts/<host>/` with `hardware.nix` and a
  `default.nix` spec; `nixosConfigurations.<host>` appears on its own.
- **A feature**: declare its option in `modules/shared/`, then add modules
  under `modules/nixos/` and/or `modules/home/` wrapped in
  `config = lib.mkIf <option> { ... }`.
- **Checking a refactor**: `just eval-all` prints every configuration's
  derivation; outputs that should not change must print the same.
- **A workaround**: add `modules/{nixos,home}/patches/<id>.nix` setting the
  fix and `my.patches.<id>` under the narrowest condition, `git add` it, then
  run `just patches`. `just patches-check` (also a flake check) fails on a
  stale index, a patch file active nowhere, or a missing `PATCH(<id>)`
  marker in an in-place change. A patch whose `staleWhen` test passes warns
  during evaluation.

## Usage

This repository uses [Just](https://github.com/casey/just) to manage common workflows.

### System Management

- **Apply System Configuration**:

  ```bash
  just system-switch
  ```

  *Applies the NixOS configuration, then commits a generation log, garbage collects, and updates home-manager.*

- **Run Post-Switch Steps Only**:

  ```bash
  just after-switch
  ```

  *Commits a generation log, garbage collects, and updates home-manager, without running `nh os switch`. Useful after running `nh os switch .` manually (e.g. `sudo` needs an interactive terminal, which isn't always available when `just system-switch` is invoked through tooling).*

- **Test System Configuration**:

  ```bash
  just system-test
  ```

  *Tests the configuration without switching bootloader, then updates home-manager.*

- **Apply Home Configuration Only**:

  ```bash
  just home-switch
  ```

### Updates & Maintenance

- **Update Everything** (the regular run):

  ```bash
  just upgrade   # or the `up` alias
  ```

  *Pulls, updates every flake input (bumping aven to its newest release) and
  commits the lock, checks the patches, then switches the system and every
  home on this host, tags the generation and garbage-collects. Needs a clean
  tree; skips the switch when nothing changed.*

- **Update Flake Inputs Only** (lock and commit, no switch):

  ```bash
  just update [input_name...]
  ```

- **Temporary Home Manager package pins**

  ```nu
  just package-versions codex
  just home-package-source codex master
  just home-package-pins
  just home-package-source codex unstable
  ```

  Use the top-level nixpkgs attribute name. A master pin applies to every
  home that selects that package through `pkgs`. The command commits the
  source change and leaves activation to `nh home switch .`.
  All pins share one locked master revision, which can move when adding a
  pin or updating flake inputs.

  The version recipe compares locked unstable with the latest upstream
  unstable and master versions. The `review-pins` skill says
  which pins can be removed now and which need `just update nixpkgs` first.
  Removing the last pin drops the master input.

- **Garbage Collection**:

  ```bash
  just gc
  ```

  *Cleans up old generations (keeps last 4 by default).*

### Shells

zsh is the login shell and `$SHELL` everywhere; on a terminal it hands over to
the interactive shell that `my.home.shell` selects. `shell-toggle` overrides
that on one machine, for shells started from then on:

```bash
shell-toggle          # flip between nushell and zsh
shell-toggle zsh      # or nu
shell-toggle status
shell-toggle reset    # back to my.home.shell
```

Typing `zsh` inside nushell stays in zsh. If nushell won't start, run
`ssh <host> shell-toggle zsh`, which never goes through it.

`home.shellAliases` serves both shells. An alias using POSIX syntax (pipes,
`&&`, variables) also needs a nushell definition in `my.home.nuCommands`;
evaluation fails without one.

### Deploying Local Services

Local homebrew projects (own repo, own git history) that a host runs as a
service — e.g. `~/Services/ledger` on `wheatley`, see `pkgs/ledger-web/` —
are fetched with `builtins.fetchGit` from `file://<path-on-that-host>`, at
the commit pinned in `pkgs/<name>/pin.json`: pushing new code to the
project repo does **not** by itself change what's built or running.

They are deliberately not flake inputs. Every host locks and updates every
flake input, and the repo only exists on the one host that runs it, so
`just update` would fail everywhere else. The `fetchGit` is only forced by
a host whose config uses the package.

Ledger's Rust package uses Crane to build dependencies separately from the
application. Source-only changes reuse compiled release dependencies; changes
to dependency manifests, `Cargo.lock`, or the toolchain/build inputs invalidate
the cache. The first build populates it and can take longer. Wheatley's system
closure retains the dependency artifacts so post-switch garbage collection
does not remove them. Keeping older system generations also keeps their caches.
This consumes extra store space in exchange for faster subsequent builds.

Rust and frontend builds use separate source filesets. Frontend edits only
rebuild the frontend; Rust edits only rebuild the backend, reusing its compiled
dependencies. Repository and crate Markdown documentation, development scripts,
and generated frontend output do not rebuild either package. Rust filesets retain
all non-Markdown files in the workspace crates, including build scripts, resources,
and vendored licenses, plus the workspace manifests and optional `.cargo`
configuration. Keep crate roots in sync with `Cargo.toml`'s workspace members.
If Rust starts embedding Markdown or the frontend adds build inputs outside
`src/`, `public/`, and the listed build configuration, update the filesets in
`pkgs/ledger-web/default.nix` accordingly.

To populate or inspect the dependency cache without activating a system:

```bash
nix build .#ledger-web-bin.cargoArtifacts
```

On Wheatley, verify cache invalidation and retention without building or
activating a system:

```bash
python3 pkgs/ledger-web/test-cache.py
```

One-time setup, per project repo, on the host it deploys to:

```bash
git -C ~/Services/<project> config receive.denyCurrentBranch updateInstead
```

A plain (non-bare) checkout refuses a push to its checked-out branch by
default. `updateInstead` makes the push also update the working tree —
but only if that tree is clean and the push is a fast-forward.

Deploy pipeline, after pushing a new commit (`git push <host-remote>
<branch>` from the project repo, updating the host's checkout per above):

```bash
ssh -t <host> -- 'cd ~/dotfiles && just deploy-service <pkg>'
```

*Bumps `pkgs/<pkg>/pin.json` to the checkout's current commit
(`just pin-service <pkg>`), commits that, then runs `system-switch`.*
Notes:

- `-t` is required: `nh os switch`'s activation step needs a real sudo
  prompt, and there's no askpass helper configured.
- If `<pkg>` was already pinned at the latest commit (e.g. re-running
  after a partial failure), `pin-service` skips without committing and
  `deploy-service` still runs `system-switch`.
- If the switch itself is then also a no-op (same generation, nothing
  changed to activate), `commit-gen` finds its generation tag already
  exists — from the run that actually deployed it — and only pushes
  instead of failing. Re-running `deploy-service` is safe either way.

Example, deploying ledger to wheatley:

```bash
# In ~/Projects/project/ledger (deploy points to ~/Services/ledger):
git push deploy HEAD:main

# Then:
ssh -t evf@wheatley.local -- 'cd ~/dotfiles && just deploy-service ledger-web'
```

#### Automatic deploy-on-push

On wheatley, pushing to `main` in `~/Services/ledger` is enough on its own —
`hosts/wheatley/services/ledger/deploy.nix` runs the pipeline above without
a manual `deploy-service` call:

- A `post-receive` hook (installed by `system.activationScripts`, since
  `.git/hooks` isn't itself a path the dotfiles repo can track) touches a
  trigger file only when `refs/heads/main` is updated. Each request includes
  the commit and a unique request ID. Non-fast-forward pushes and branch
  deletions are rejected by the receiving repository.
- A `systemd.path` unit watches that file and runs the deploy chain, split
  by privilege so nothing ever needs sudo or a password: `just
  pin-service ledger-web` and `nix build` as `evf`, then set the system
  profile and run `switch-to-configuration switch` as **root**, then `just
  after-switch` as `evf` again. Pinning failures stop deployment; the pinned
  revision must match the request. After activation, the service checks
  `/api/accounts` before reporting success.

The `evf` steps need to push/tag over SSH; they use `evf`'s
`gpg-agent`-backed SSH auth socket, which — because `evf` has
`loginctl linger` enabled — stays up with no session logged in. That
key's passphrase cache (`modules/home/core/auth/gpg.nix`, 12h TTL) can still go cold
with nothing around to unlock it; if so, deployment records a bookkeeping
warning after confirming that the application is healthy. Application failures
and bookkeeping warnings are separate outcomes in
`/run/ledger-deploy/status.json` (revision, request ID, phase and state).

Use `just dev` in `~/Projects/project/ledger` to edit against its separate
local database, or `just dev reset` to refresh that database from production.
After committing, `just deploy` runs checks, pushes the current commit to
Services' `main`, and waits for deployment and API health. Retrying the same
commit explicitly queues a fresh request. `just deploy-status` shows the
last result and systemd status. Deployments never copy development data.
After changing the deployment module, activate it once with
`sudo nixos-rebuild switch --flake ~/dotfiles#wheatley` before using the
client. Its protocol-version check prevents pushes to an outdated watcher.

The hook, pipeline and client can be tested without touching the running
service or databases:

```bash
python3 hosts/wheatley/services/ledger/test-deploy.py
```

To add this for another service, copy `services/ledger/deploy.nix`'s shape,
swapping the repo path, `pkgs/<pkg>` name, and the hostname/uid it
already derives at runtime.

## Installation

1. Clone the repository:

   ```bash
   git clone <repo-url> ~/dotfiles
   cd ~/dotfiles
   ```

2. Build/Switch to the configuration for your host:

   ```bash
   # If you have 'just' and 'nh' installed already:
   just system-switch
   
   # Or manually using nixos-rebuild:
   sudo nixos-rebuild switch --flake .#<hostname>
   ```

### Dashboard host deployments

The dashboard reads from anywhere on the LAN or tailnet, but everything behind
its login (buttons, terminals, Pluto, switch output) answers only over the
tailnet: from the LAN it refuses before asking for the password, which plain
HTTP would carry in the clear. Open it by its tailnet name, `http://wheatley`,
to use the browser controls.

The Homelab rofi menu authenticates actions with OpenSSH over the LAN or
tailnet. Wheatley authorizes the GLaDOS public key for the menu. To enable
another client, add its public key to `my.homelab.dashboardSshAuthorizedKeys` on
Wheatley. OpenSSH uses your local identities and agent as usual. Load an
encrypted key into your agent before using the menu, and make sure the
Wheatley host key is trusted for the name the menu uses (`wheatley` on the
tailnet or `wheatley.local` on the LAN).

### Heartbeat

Wheatley pings [healthchecks.io](https://healthchecks.io) every minute
(`hosts/wheatley/services/heartbeat.nix`). When the pings stop, because he
crashed or lost power or internet, healthchecks.io sends the alert. The check
is set there to a period of 1 minute and a grace time of 5; its ping URL is the
`healthchecks/wheatley-ping-url` secret.

### Home Assistant

Home Assistant runs on Wheatley
(`hosts/wheatley/services/home-assistant/`), on the LAN and tailnet only:

- `https://wheatley.taild628c9.ts.net:8443` on the tailnet, with a trusted
  certificate. Use this one in the Companion app, at home too.
- `http://wheatley.local:8123` on the LAN. The login crosses the LAN
  unencrypted.
- **Home**, beside **Config** on the dashboard, opens it inside the dashboard
  at `/home/`.

**After the first start, create the owner account at once.** Until then
anyone on the LAN or tailnet can. Set the home's name, location and units
there: this repository is public, and setting any of them in Nix locks them
all in the UI.

Add devices and automations in the UI. Nix sets which integrations have
their dependencies installed: when one fails to set up for a missing module,
add its name to `extraComponents`. It also reasserts the proxy and framing
settings under **Settings → System → Network** on every start.

Snapshots go to the NAS drive share every night (`backup.nix`), with the
database copied apart into `snapshot/`. To restore, stop
`home-assistant.service`, run
`sudo restic-home-assistant restore latest --target <dir>`, copy
`/var/lib/hass` back, and put the database from `snapshot/` into `/var/lib/hass`
as the `hass` user.

The F-Droid build of the Companion app has no location tracking, so it can't
tell who is home. Its notifications need **Always** in the app's WebSocket
(local push) setting, and Tailscale on when away.

### Agent sessions

Choose **Manage → Sessions** on an online NixOS host over Tailscale and
sign in with the dashboard login. Search the primary user's recent Codex and
Claude Code sessions by project, title or ID. The list refreshes every 20
seconds.
**Recent** means no live activity was reported. Remote Control shows Codex's
connection state and whether the Claude service is running.

**Open in Claude** uses a live Remote Control link when available.
**Open locally** requires the Codex desktop app on the session's own machine.
From another machine or phone, confirm **Open terminal** to resume on the
host in a new browser tab. Allow pop-ups for the dashboard. Reopen from
**Sessions** if the one-use link expires or you close the terminal.

Deploy the system and Home Manager changes on Wheatley and each target host.
On the host, `ai-resume --json` lists the same metadata, and
`ai-resume --session <claude|codex> <uuid>` resumes an exact match.
The usual `ar` picker still works.

### Host processes

Open **Manage → Processes** on an online NixOS host tile over Tailscale and
sign in with the dashboard login. If the host goes offline, the view links
to cached generation history in **Config**. Use **Change host** to move between machines. The existing
**Tasks** panel still shows Wheatley's usage by service.

The process view samples every three seconds while visible. CPU needs two
samples. Host CPU covers all cores, while 100% for a process means one busy
core. RSS includes shared memory. Search by name, PID, user or service, sort
by usage, or pause updates to inspect a busy list.

Select a process to see its owner, service, state and runtime. **Terminate**
sends SIGTERM. **Force kill** sends SIGKILL and can lose unsaved work. Each
action requires confirmation and can affect system services and other users.
The result distinguishes signal delivery from confirmed exit. A service
manager may start a replacement with a new PID.

Deploy Wheatley's dashboard and the updated NixOS configuration on each
managed host before using process controls. See [svcctl](docs/svcctl.md#processes)
for access and protection details.

### Host management

Open **Config** beside **Tasks** on Wheatley’s dashboard. The page opens
with shared Git history and no host selected. Choose a host below the graph
to open **Updates**, **History** or **Compare**. Updates shows the switch
status, recent output, controls and local repository. Selecting another host
keeps the same tab and loads that host’s data.
On phones, **Jump to host** skips the graph. Each confirmation names the
target host.

Use **Manage** on a host tile for **Processes** and **Sessions**. It opens
on Processes. **Change host** keeps the current view when available.

Config shows progress for switches, upgrades, rebases and config
pushes. Other dashboard clients see the same active operation and cannot
start a second checkout action on that host. On a managed host, run
`hostctl status | from json` in Nushell for a read-only snapshot. Wheatley
also supports hosts running the previous SSH dispatcher during rollout.
See [host control](docs/svcctl.md) for permissions and retry behavior.

**Offline** means the dashboard can’t reach the host. It may be powered off
or disconnected. Live controls return automatically when NixOS is reachable.
You can still browse cached generation history and previously fetched
comparisons. Windows and unavailable status checks have separate notices.

Host tiles show reachability, uptime, updates in progress and failures,
including failed pushes. Select a host in **Config** and expand **Recent switch output**
below the update stages to read the journal. For a successful run, open
**Details** first. Active runs, failures and failed pushes stay expanded.
If the request itself fails or the outcome is unknown, refresh before retrying.

**Git history** combines origin/master and each host’s local master. Shared
commits appear once. A dashed line marks omitted history. The graph keeps
four recent commits per history group, each known running revision and the
newest numbered generation tag for each host. **Running #N** identifies a
recorded deployment. **Dirty base** means the build included uncommitted
edits. Tags alone don’t identify the running generation.

Git history requires the dashboard login over Tailscale. Offline hosts may
show cached information. Older hosts can provide partial history until their
configuration is updated. Use **Refresh** to request fresh reports.

**Local repository** shows tracked edits and how far the selected host is
ahead or behind origin/master. **Check remote** refreshes the comparison
and missing tags. Review tracked edits before committing them as WIP.

**Rebase** in **Local repository** updates the host’s local master when it
is behind or has diverged. Commit or stash tracked edits on the host first.
Review the two revisions and confirm. The host fast-forwards or replays its
local commits onto the checked origin/master revision. A conflict aborts
the rebase and lists the affected files. Rebase leaves generation tags and
the running system alone and never pushes.

**Push config** commits tracked edits as WIP and pushes master and the host's
missing, reachable generation tags without switching. Untracked files stay
local. These Git actions require the dashboard login over Tailscale.

The host rechecks the checkout and remote before rebasing or pushing and
refuses stale confirmations. If Git rejects the push
after the WIP commit, that commit stays local for a retry. Deploy the
updated host configuration on Wheatley and the target host to enable this.

On Wheatley, GLaDOS and Chell, `my.services.dotfilesSwitch.allowPrimaryUserTest`
lets the primary user run `systemctl start dotfiles-system-test.service`
without a password. This grants effective root access through the editable
checkout. Polkit checks the account, unit and start action. The agent
agreement requires direct approval for each run and retry, and Codex has
a prompt rule for the command. Other processes running as the primary user
can start the unit without that conversation.

`allowPrimaryUserSwitch`, set on the same hosts, does the same for
`systemctl start dotfiles-switch.service`, the full switch. It grants no more
access, since that unit also builds the editable checkout, but it also tags
and pushes. The agreement asks for approval of each full switch, and Codex
has a prompt rule for it too.

In **History**, search by number, revision, version or status. Expand a row
to see changes since the preceding kept generation. **Filter in Compare**
opens those changes with package search and change filters. In **Compare**,
choose **From** and **To** to compare any two kept generations. Comparisons
require the updated host-report on remote hosts.

**System test** first tries to rebase the host’s master onto origin/master,
keeping tracked edits uncommitted. If it can’t (offline, a conflict, another
branch), it says so in the switch output and tests the checkout as it is. It
builds the checkout, including tracked edits,
and activates NixOS without changing the boot default. After activation it
switches every user’s Home Manager. **Home changes persist after reboot.**
The test skips committing, tagging and pushing. It can restart live
services. Deploy the updated configuration on Wheatley and the target host
before using this button.

**Full upgrade** under **Config → select a host → Updates → Controls** runs the unattended
form of `just upgrade`. Start on master with no tracked edits. The host
rebases onto origin/master, updates all flake inputs, attempts the aven
release bump and commits input changes. If neither the pull nor the update
changed HEAD, the run ends there. Otherwise it checks patches, switches
NixOS and every home, and runs `nh clean all --keep 4 --no-gcroots`.
Services may restart and older generations may be deleted. The dashboard
service then tags the generation and attempts the same push as Full switch.
Follow the stages and **Recent switch output** on the status card. Deploy
the updated configuration on Wheatley and the target host before use.

**Full switch** uses the existing dashboard login and rebases local commits onto
master before building, activating, and switching Home Manager. Uncommitted
changes to tracked files are first committed as a `wip:` commit. The service
refuses other branches and aborts a conflicting rebase. After a successful
system and Home Manager switch, the host attempts to push **all commits up
to the switched revision, including WIP commits**, to `origin/master` along
with the generation tag `<host>-<generation>`. The push is atomic and never
forced. The service pushes with the host's own deploy key (see
[Deploy keys](#deploy-keys)), never the primary user's SSH agent, and gives
up after 30 seconds. A failed push leaves the switch successful and appears
separately on the tile and Config page, with its kind (network, key refused,
refs rejected, key missing) in the tooltip. Check **Recent switch output**
for Git's error.

Hosts also export the raw tag object to `/var/lib/dotfiles-switch/tags`.
Wheatley collects missing tags after switches and every 15 minutes. Its
publisher can publish a tag once its commit is on GitHub.
The page shows the stage a switch is
at and, when one fails, the stage and reason. A run that systemd ended
before its last stage (the switch changed the running unit) is reported as
`interrupted`, never as a success, and pushes nothing. `just system-switch`,
`system-boot` and `system-test` refuse to run while a dashboard switch is in
progress. **Home only** does the same pull, then switches every user's
Home Manager on that host, leaving the system as it is; it tags nothing, and
all four actions share the same checkout and run one at a time. Recent switch
output shows the latest 300 journal lines from the current boot, capped at
256 KiB; it refreshes while expanded during a switch. Unlike host status, it
needs the dashboard login. Remote output requires the updated remote-control
command. Roll out host configuration changes before using the new remote
features.

### Deploy keys

Post-switch pushes and **Push config** run unattended, so they use a GitHub
deploy key unique to the host instead of anyone's SSH agent. The key is used
only through `GIT_SSH_COMMAND` (`modules/nixos/services/_deploy-key.nix`):
`-F /dev/null`, `IdentityAgent=none`, `IdentitiesOnly=yes`, batch mode and
GitHub's pinned host key. The push goes to the pinned
`git@github.com:eliseuv/dotfiles.git`. Interactive Git, anonymous HTTPS
reads and the repository's `origin` are unchanged. Without
`my.services.dotfilesSwitch.deployKey.enable`, pushes fail with "no deploy
key configured" and never fall back to a personal key.

A deploy key with write access can rewrite `master` for every host. Revoke
one immediately if its host is compromised.

**Provision** a host (once per host; `<host>` is its name):

```sh
dir=$(mktemp -d) && ssh-keygen -q -t ed25519 -N '' -C "dotfiles-deploy-<host>" -f "$dir/key"
gh repo deploy-key add "$dir/key.pub" --repo eliseuv/dotfiles --allow-write --title "<host>"
sops set secrets/hosts/<host>.yaml '["dotfiles"]["deploy-key"]' "$(jq -Rs . < "$dir/key")"
shred -u "$dir/key" "$dir/key.pub" && rmdir "$dir"
```

Then set `my.services.dotfilesSwitch.deployKey.enable = true;` in the
host's `default.nix` and switch it. A host with no `secrets/hosts/<host>.yaml`
yet needs its recipient in `.sops.yaml` and `my.secrets.system.enable`.

**Rotate** by repeating the commands (the new title must differ or the old
key removed first), then switch; remove the old key with
`gh repo deploy-key delete <id> --repo eliseuv/dotfiles` (`list` shows ids).
**Revoke** by deleting the key on GitHub. The host's pushes then fail as
"key refused" until it is replaced.

**Retry** a failed push from the dashboard: **Push config** publishes
master and the missing tags. No switch is needed.

### Giving a host a dashboard tile

A tile names its machine once, in wheatley's config:

```nix
homelab.services.glados.dashboard = {
  name = "GLaDOS";
  group = "Desktops";
  icon = "mdi-robot-industrial";
  link = false;
  host = "GLaDOS";
  ports = ports.GLaDOS.dev; # optional: its dev servers' ports menu
};
```

Its buttons follow from what that host enables in its own
`hosts/<name>/default.nix`: wake (any host with a MAC in `my.wakeOnLan.hosts`),
power off and restart (`my.services.remotePowerOff`), switch and the host page
(`dotfilesSwitch`), Tailscale on/off (`remoteTailscale`), the ports menu's
start/stop (`remoteUnits`) and its terminal (`ttyd`). Those settings must stay
in `default.nix`, where wheatley reads them; the host's build fails otherwise.
A terminal also needs the host's tailnet address and ttyd port in
`modules/nixos/homelab/network.nix`. Machines outside `hosts/`, like the NAS,
are described in `homelab.externalHosts` instead.
