# svcctl: Wheatley's server controller

svcctl is the daemon behind the homelab dashboard's controls. It runs on
wheatley, the always-on server, and does three jobs:

- **Commands.** Start, stop and restart services. Wake, power off, reboot and
  switch hosts. Turn Tailscale on and off on other hosts. Inspect and signal processes.
- **Live status.** Whether each machine is up, the state of each unit and
  switch, Tailscale, open ports, latency, and per-service resource usage.
- **Host pages.** A read-only API over each host's NixOS generations, closure
  diffs and deploy state against master.

The coordinator uses the Python standard library and runs unprivileged behind
the dashboard's nginx, on a Unix socket (`/run/svcctl.sock`) shared with the
restricted SSH account for menu actions. Every
remote operation, read or write, leaves wheatley as an SSH login to a
dedicated user on the target host. That user's only key is pinned to a forced
command that passes a single verb and its arguments to `hostctl`. Local
actions call the same executable directly. Each build includes only the
commands enabled for its caller. The existing services retain ownership of
Git credentials, session tickets, process signals and privileged activation.

## Contents

1. [Components](#components)
2. [Configuration, fixed at evaluation](#configuration-fixed-at-evaluation)
3. [HTTP API](#http-api)
4. [Live state](#live-state)
5. [Actions](#actions)
6. [Host pages](#host-pages)
7. [Target side: the forced command](#target-side-the-forced-command)
8. [Enforcement layers](#enforcement-layers)
9. [Failure handling](#failure-handling)
10. [Operating it](#operating-it)
11. [Known limitations](#known-limitations)
12. [Source map](#source-map)

## Components

```mermaid
flowchart LR
  subgraph clients["Clients (LAN + tailnet)"]
    browser["Browser<br/>Homepage + controls.js<br/>/config/ and /hosts/"]
    waybar["waybar<br/>wheatley.sh"]
    rofi["rofi<br/>wheatleymenu"]
  end
  subgraph wheatley
    nginx["nginx, dashboard vhost<br/>status open, login on the tailnet only"]
    menu_ssh["sshd → svcctl-ssh<br/>forced command"]
    svcctl["svcctl, /run/svcctl.sock<br/>/api/svc/ + /api/hosts/"]
    systemd["systemd / logind<br/>(polkit-gated D-Bus)"]
    eval["dotfiles-eval.timer<br/>master.json"]
    ssh["OpenSSH<br/>one shared connection per host"]
  end
  subgraph targets["Other hosts"]
    dispatch["sshd → remote-control → hostctl<br/>forced command"]
    nas["Companion Cube (NAS)<br/>WoL + SNMP"]
  end
  browser & waybar & rofi --> nginx --> svcctl
  rofi -- "actions over SSH" --> menu_ssh --> svcctl
  svcctl --> hostctl --> systemd
  svcctl --> ssh --> dispatch
  svcctl -- "ping, TCP connect, WoL" --> targets
  svcctl -- snmpget --> nas
  eval --> svcctl
```

- **One process, one key.** The command API and the read-only host-page API
  share the process and the single SSH key (`svcctl/poweroff-ssh-key` in
  sops). The targets can't tell a read from a command, so there's no separate
  read-only boundary to claim.
- **Terminals don't go through svcctl.** nginx proxies `/<host>/terminal/`
  straight to each host's ttyd over the tailnet, behind the same login as the
  actions.
- **Rofi actions use SSH.** Wheatley accepts keys explicitly listed in
  `my.homelab.dashboardSshAuthorizedKeys` and runs a forced command that submits
  the action to svcctl's Unix socket. The same action and target allowlists
  apply to browser and menu requests.
- **Requests never wait on the network for live state.** Remote state is kept
  by background threads, and `GET /api/svc/status` answers from memory. The
  only exception is this host's own switch and unit states (see
  [Live state](#live-state)).

## Configuration, fixed at evaluation

Nothing in svcctl can be configured at runtime. Its whole configuration is
one JSON file in the Nix store, passed as `argv`, so a request can only name
a tile; it can never name a unit, host or command.

### Where it comes from

A dashboard tile is declared as `homelab.services.<name>.dashboard`
(the tiles live in `hosts/wheatley/system.nix`).

- **A host tile** sets `host`. Its buttons, terminal, host page and uptime all
  follow from what that machine enables (`dashboard/_machines.nix`):
  - a host in `hosts/` is read from its own `my.services` through `hostSpecs`;
  - a machine outside the flake (the NAS) is read from
    `homelab.externalHosts`.

  The target hosts generate their side of the contract from the same
  `my.services.*` flags, so a button exists exactly when the host's forced
  command accepts its verb.
- **A service tile** sets `unit`, plus `unitHost` when the unit runs on
  another host.
- **A `ports` menu** lists TCP ports to report open or closed. An entry may
  carry its own `unit`.

`dashboard/switches.json` maps each switch kind to its public verb, unit
and label. The Nix modules use `services/_switches.nix` for service names,
polkit, dispatch, mutual exclusion and journal filters. The same file drives
the Just guard, Git helper, coordinator and Config page. Keep the service steps
and confirmation copy specific to each operation.

`controls.nix` turns these declarations into the config, the polkit rules,
the nginx locations and assertions. The build fails on:

- an unknown host;
- a `unitHost` without a `unit`;
- a remote unit missing from that host's `my.services.remoteUnits`;
- more than one SNMP secret.

### Sections

In each entry, `hosts` is `[]` for wheatley itself and otherwise the names to
SSH to, tried in turn: the MagicDNS name, then the mDNS name, or an external
machine's address. `machine` names the entry's machine in `probes`, and is
`null` for wheatley.

| Section | Keys: tile name to | Purpose |
|---|---|---|
| `units` | `{unit, hosts, user, machine}` | Units the tile buttons may start, stop or restart. Ports entries with a unit are named `"<label> · <tile>"`. |
| `wake` | `{mac, host, user, poweroff, machine}` | Wake-on-LAN targets. `host` is the LAN name that power-off logs in to. |
| `reboot` | `{hosts, user, machine}` | Hosts that can be rebooted. |
| `switch` | `{hosts, user, machine}` | Hosts supporting system switches, system tests and home switches. |
| `tailscale` | `{hosts, user, machine}` | Hosts whose Tailscale can be toggled. |
| `ports` | `{hosts, ports, machine}` | TCP ports to report open or closed. |
| `probes` | machine to `{hosts, lan, mac}` | What to ping to tell a machine is up. Machines it can wake also have their LAN name and MAC. |
| `tiles` | list | The public part, in dashboard order: each tile's controls, page, uptime host, terminal and ports. Served as is. |
| `tailnet` | `{domain, address}` | For links to other hosts' ports by the name the client used. |
| `pages` | `{hosts, eval_file}` | The host pages' configuration, set by `hosts.nix`. Only present when there are host pages. |

The `tiles` list is the only description of the controls that clients get.
Unit names, SSH targets and MACs stay in the private sections.

svcctl checks the config at startup. A missing section or key, or a
`machine` with no probe, stops it with a message naming each problem.

## HTTP API

Every `/api/svc/` request must carry the `X-Svcctl: 1` header. Browsers only
send a custom header cross-origin after a CORS preflight, which svcctl never
approves, so this keeps other websites from driving the API through a
visitor's browser. `/api/hosts/` is read-only and doesn't need the header.

| Endpoint | Method | Login | Returns or does |
|---|---|---|---|
| `/api/svc/status` | GET | no | Live state (below) |
| `/api/svc/usage` | GET | no | `{cores, memory_total, services: [{unit, label, cpu, memory, tasks, read, write}]}` from the cgroup tree |
| `/api/svc/tiles` | GET | no | `{tiles, tailnet}` from the config |
| `/api/svc/config/[?refresh=1]` | GET | tailnet only | Shared graph, host markers, freshness and partial history flags |
| `/api/svc/config/<tile>` | GET | tailnet only | Local and remote master revisions, ahead/behind counts, tracked changes, missing tags and a confirmation token |
| `/api/svc/config/<tile>/rebase/<token>` | POST | tailnet only | Rebase clean local master onto the confirmed remote revision |
| `/api/svc/config/<tile>/<token>` | POST | tailnet only | Recheck the comparison, commit tracked edits as WIP and push master and missing generation tags atomically |
| `/api/svc/sessions/summary/<tile>` | GET | tailnet only | Working, running and waiting counts for authenticated tiles |
| `/api/svc/sessions/<tile>` | GET | tailnet only | Recent session metadata and Remote Control status |
| `/api/svc/sessions/<tile>/<codex or claude>/<uuid>` | POST | tailnet only | One-use terminal launch ticket |
| `/api/svc/processes/<tile>` | GET | tailnet only | Host CPU counters, RAM, swap, load and process snapshot |
| `/api/svc/processes/<tile>/<TERM or KILL>/<pid>/<token>` | POST | tailnet only | Signal one process and report whether it exited within 700 ms |
| `/api/svc/switch-log/<tile>` | GET | tailnet only | `{output, fetched_at, truncated}`: the last 300 journal lines of all four switch units, capped at 256 KiB |
| `/api/svc/<action>/<tile>` | POST | tailnet only | `202 {"ok": true}` on success; see [Actions](#actions) |
| `/api/svc/login` | GET | tailnet only | Asks the browser for the login, then redirects to `/` |
| `/api/hosts/<host>[?refresh=1]` | GET | no | The cached report, uptime, addresses and deploy status |
| `/api/hosts/<host>/diff/<n>` | GET | no | Closure diff of generation n against the one before it |
| `/api/hosts/<host>/compare/<a>/<b>` | GET | no | Closure diff between any two kept generations |

"tailnet only" means nginx asks for basic auth, and from outside the tailnet
refuses with 403 before it can ask. See
[Enforcement layers](#enforcement-layers).

### Shared Git history

The **Config** shortcut opens `/config/`. Selecting a machine navigates
to `/config/?host=<host>#target`. The picker resolves the host to a switchable
tile before enabling actions. The active document owns its confirmation
token and log requests. Config keeps Updates, History and Compare under
the host picker. History and Compare use the cached generation API even
when the host is offline. Manage opens Processes and also offers Sessions.
Old Manage links with `#overview`, `#history` or `#compare` redirect to
the corresponding Config view with the same host.

The aggregate GET uses the same authentication as individual comparisons.
It returns immediately and refreshes reachable hosts concurrently on demand,
normally at most once a minute per host. The page polls while refreshes are
pending. Successful graph reports stay in memory through outages until
svcctl restarts. The newest successful report supplies origin/master.
Older dispatchers can supply refs without parent information. The graph
labels incomplete history and draws only known ancestry.

The coordinator combines parent relationships by SHA before collapsing
hidden paths. Each displayed parent edge carries the number of skipped
commits. Only per-host comparisons return tracked files and confirmation
tokens. Every write still targets a specific tile.

### Manual config rebases and pushes

The host's `dashboard-config.socket` accepts requests from the dashboard
agent only. Its service runs as the primary user inside the checkout.
The comparison queries the push destination directly and fetches missing
history without moving tracking refs. The token covers the destination,
revisions, tracked diff and proposed tags. Under the same checkout lock as
the switch pull step, the service rechecks that token and all four switch
units. Rebase requires master, a clean index and tracked files, and no
unfinished Git operation. It uses the confirmed remote commit directly and
aborts on conflicts. Only push requires the host deploy key. It uses
explicit object IDs, never forces a ref and leaves the switch result alone.

### Agent sessions

The dashboard login protects all three requests. Tile summaries skip the
authentication challenge if the browser has no credentials. Session requests
go to `/run/dashboard-sessions.sock` (0600, owned by `svcctl` on Wheatley or
`remote-control` elsewhere). The socket starts a helper as the primary user.
`ai-resume --json` lists up to 200 sessions without transcript previews,
prompt fallbacks or full project paths. Titles and project names can still
contain sensitive information. Codex's private app-server socket provides
live thread status. Standalone threads may only appear as recent. A Claude
registration must match the process start time to contribute a bridge URL.

After confirmation the helper stores only a provider and UUID under the
user's runtime directory. The new ttyd tab passes a random ticket using
`?arg=`. The launcher accepts exactly one ticket, consumes it once within
45 seconds and runs `ai-resume --session`. The picker resolves the original
directory and resume command on the host. Normal terminal links without a
ticket still open the persistent zellij session.

### Processes

Both operations require the dashboard login, including reads. Hosts with
`dotfilesSwitch` expose snapshots through the existing control channel.
The unprivileged reader samples Linux `/proc`, omitting command lines and
environments. CPU rates are computed between samples in the browser.

Each host accepts actions on `/run/dashboard-signal.sock` (0600, owned by
`svcctl` on Wheatley or `remote-control` elsewhere). The socket starts a
single-request service with only `CAP_KILL`. Dashboard operators can interrupt
other users and root services. The helper rejects PID 1, kernel threads,
exited processes and selected essential services, including the dashboard,
SSH, Tailscale, systemd and dotfiles switches. The protected list lives in
`processes.py` and does not cover every service a host might depend on.

The helper opens a pidfd and checks the snapshot identity against the current
boot, PID, start ticks, effective UID, process name and cgroup. A mismatch
requires a fresh selection. Delivery and exit detection use that same pidfd.
A successful signal can leave the process running, particularly with SIGTERM.

### Status response

```json
{
  "tiles":   {"<tile>": "up | down | windows | unknown | <systemd state>"},
  "switch":  {"<tile>": "idle | switching | failed | unknown"},
  "switch_detail": {"<tile>": {"invocation", "stage", "result", "message", "kind"} | null},
  "operations": {"<tile>": {"id", "kind", "state", "stage", "started_at", "finished_at"?, "error"?}},
  "hosts": {"<tile>": {"generation", "uptime", "capabilities", "fetched_at", "age"}},
  "tailscale": {"<tile>": "on | off | unknown"},
  "ping":    {"<tile>": 1.2 | null},
  "ports":   {"<tile>": {"<port>": true | false}},
  "lan":     {"<wake tile>": true | false}
}
```

- **`operations`** records the latest checkout action per tile. The coordinator
  reserves the tile before dispatch. An accepted request can move to running
  and then succeeded or failed. A quick operation may finish between polls.
  Switch progress follows systemd and can be reconstructed from its invocation
  after a restart. Manual rebase and push requests keep their original HTTP
  responses. Their progress lives in memory and Git errors stay in the
  authenticated response. A transport failure leaves the outcome unconfirmed.
- **`hosts`** contains the last snapshot for each updated host, with its age in
  seconds. The generation number is null when the active system differs from
  the profile or the profile cannot be resolved. The graph uses the detailed
  generation report. Older hosts can omit the entire snapshot.
- **`tiles`.** Host tiles show their machine's state. `windows` means a
  machine it can wake answers as Windows: it is on, but has no login. Unit
  tiles show `systemctl is-active` output; a remote unit shows it only while
  its host is up.
- **`lan`.** Whether a wake tile's machine answers on the LAN. A machine that
  is `up` with `lan: false` is away and reachable only over the tailnet. Wake
  and power-off can't reach it there, so the dashboard and the rofi menu offer
  neither.

Errors are JSON `{"error": "..."}`:

| Status | Meaning |
|---|---|
| 403 | Missing header |
| 404 | Unknown tile or action |
| 409 | Checkout operation in progress or confirmation rejected |
| 500 | The command failed, or an unexpected error (logged) |
| 502 | The remote side failed |
| 503 | No SSH key |
| 504 | SSH timed out |

## Live state

Background threads keep remote state in memory. Each poll that logs in to a
host goes over that host's shared SSH connection, so a host that stays up
costs one login, not one per poll.

| What | How | How often |
|---|---|---|
| Machine up/down | `ping`, once per machine (see below) | Every 5 s while it answers; every 30 s while down; every 5 s for 3 min after a wake, power-off or reboot from here |
| Open ports | TCP connect to the first name (tailnet) | Every 5 s; only while the machine is up, or always for wheatley |
| Remote switch, units and Tailscale | One `status` per reachable machine | Every 30 s, every 5 s during a switch or unit transition, and after actions and reachability changes |
| Service usage | cgroup files under `system.slice` and `user.slice` | Every 3 s |
| This host's switch and units | `hostctl status` | On request, shared by requests less than 3 s apart, forgotten after any action |

### Probing a machine

There is one probe per machine, however many tiles act on it: the Chell tile
and the Pluto · Chell tile share one. Each round:

1. **LAN name.** A machine it can wake has its LAN name pinged first, so a
   machine at home costs one ping. An answer means it is on the LAN.
2. **Other names.** Otherwise its SSH names are tried in turn (tailnet first).
   The LAN name is skipped when it appears there in another case. An answer
   means it is up but away.
3. **Windows check.** If nothing answered and the machine has a MAC, svcctl
   checks whether it booted into Windows. Windows answers no mDNS but still
   pings at its LAN address, found from:
   - the kernel's ARP table entries for its MAC (passive: no ARP sweep, so
     after a restart this relies on Windows' own LAN chatter);
   - the address its LAN name last resolved to.

   The MAC is checked again after the ping, since DHCP may have given an old
   address to another device.

An answer with a TTL between 65 and 128 is Windows: Linux and the NAS send
64, Windows 128, and a LAN hop takes nothing off.

### Switch tracking

Each host runs `dotfiles-switch.service`, `dotfiles-system-test.service`,
`dotfiles-upgrade.service` or `dotfiles-home-switch.service`. The units
share one status. A system test
rebases onto origin/master if it can, then
activates NixOS in test mode, then switches every user's Home Manager.
It skips the system profile change, generation tag and push.

Full upgrade requires a clean master checkout. The service records HEAD
before the pull and runs the input update phase of `just upgrade` as the
primary user. An unchanged HEAD ends the run with stage `unchanged`.
Otherwise the service runs `just patches-check` before building and uses
the full switch activation and home steps. A fixed root step runs `nh clean
all --keep 4 --no-gcroots` before the usual tag and deploy-key push.
No root step runs the checkout's Justfile.

`switch-status` prints `{ActiveState, Result, InvocationID, last}`, where
`last` is the status the unit keeps of its latest run: the stage it reached,
its result (systemd's, or `interrupted` when the run ended before its last
stage), the reason it failed, the generation's tag and the independent
`push` outcome (`success`, `failed` or null when no push was attempted).

- **Telling runs apart.** `start --no-block` returns before the run begins,
  and until it does, the unit still shows the run before. So svcctl records
  the previous run's ID when it starts a switch (the `switch` verb prints the
  status before starting), and counts the tile as switching until a different
  run is seen.
- **A switch that never starts.** If no new run appears within 60 s, the tile
  shows `failed` with "the switch didn't start".
- **Unloaded units.** systemd unloads an inactive unit and resets its
  `Result`, so a failed run that has ended is known only from `last`.
- **Old hosts.** A host not redeployed since `switch-status` gained JSON
  prints two lines instead. These say neither the run nor its detail, and are
  trusted after the grace period.
- **Tags.** When a remote switch ends, svcctl starts `$SVCCTL_TAG_COLLECT`
  (`tags.nix`), which publishes missing generation tags as a fallback.

## Actions

The coordinator looks up the tile and passes the fixed verb through
`host_client.request()`. Local calls run `hostctl`. SSH sends the verb to
the forced command. Reads can try another address after timeout or SSH exit
255. A write can try another address only on a clear DNS or connection
failure before dispatch. After an ambiguous disconnect, check the host
before retrying. Wake-on-LAN stays on Wheatley.

| Action | Tile in | Here | Remote |
|---|---|---|---|
| `start`, `stop`, `restart` | `units` | `systemctl --no-block <verb> <unit>` (polkit) | `<verb> <unit>` |
| `wake` | `wake` | UDP magic packet to `255.255.255.255:9` | none |
| `poweroff` | `wake` with `poweroff` | none | `poweroff`, to the LAN name only |
| `reboot` | `reboot` | `systemctl --no-block --check-inhibitors=no reboot` (polkit) | `reboot` |
| `upgrade` | `switch` | `systemctl --no-block start dotfiles-upgrade.service` (polkit) | `upgrade` |
| `system-test` | `switch` | `systemctl --no-block start dotfiles-system-test.service` (polkit) | `system-test` |
| `switch`, `home-switch` | `switch` | `systemctl --no-block start dotfiles-(home-)switch.service` (polkit) | `switch`, `home-switch` |
| `tailscale-on`, `tailscale-off` | `tailscale` | none | same verb |

- **Returning at once.** Long actions return 202 straight away and the page
  re-reads the status on a back-off schedule. `--no-block` matters twice: a
  slow stop (Minecraft saving the world) would otherwise hold the request
  open, and a reboot's reply would never make it back through nginx.
- **Hiding the delay.** After a remote unit or Tailscale action, svcctl sets
  the expected state straight away; the next poll confirms it.

### A remote switch, step by step

```mermaid
sequenceDiagram
  participant B as Browser
  participant N as nginx
  participant S as svcctl
  participant H as GLaDOS sshd
  participant U as dotfiles-switch
  B->>N: POST /api/svc/switch/GLaDOS (X-Svcctl, Basic)
  N->>N: tailnet? auth_basic
  N->>S: proxy to /run/svcctl.sock
  S->>H: ssh remote-control@glados.<tailnet> switch
  Note over S,H: exit 255: retry glados.local
  H->>H: print switch-status (the run before)
  H->>U: systemctl start --no-block
  H-->>S: previous status, exit 0
  S-->>B: 202 {"ok": true}
  S->>S: begin_switch(), wake the host watcher
  loop every 5 s while switching and reachable
    S->>H: status
  end
  B->>N: GET /api/svc/status every 3 s during the operation
```

## Host pages

`host_pages.py` serves `/api/hosts/`, which the host pages (`/hosts/`), the
tiles' uptime and the bar read.

- **Reports.**
  - A refresher per host runs `host-report generations` every 300 s: here
    directly, otherwise over SSH. A page can ask for a refresh sooner with
    `?refresh=1`, but no more than once per 30 s.
  - Reports are cached in `/var/lib/svcctl/reports`, so a host that is off
    still shows its last one.
  - The response's `refreshing` flag tells the page to keep polling.
- **The NAS.** A machine with only SNMP has its uptime read with `snmpget`
  (`hrSystemUpTime.0`, not `sysUpTime.0`, which restarts with the SNMP
  agent). The SNMPv3 config is at `$SVCCTL_SNMP_CONF`.
- **Addresses.** A host's LAN address is resolved from its mDNS name and kept
  in `addresses.json` for when it's off. Its tailnet address is fixed.
- **Deploy state.** This is a store-path comparison against
  `dotfiles-eval.service`'s evaluation of master
  (`/var/lib/dotfiles-eval/master.json`, every 10 min), not a build:
  - `current`: the host runs what master builds;
  - `pending`: master's system is the newest generation but isn't running (a
    boot switch, or a failed activation);
  - `differs`: anything else;
  - `unknown`: no report or no evaluation.
- **Diffs.**
  - `diff/<n>` and `compare/<a>/<b>` run `host-report` on the host and are
    cached in `/var/lib/svcctl/diffs` for good, keyed by the two store hashes,
    since a generation never changes.
  - Concurrent requests for the same diff share one run.
  - Generation numbers are checked against `^[0-9]+$` here, and again by the
    forced command.

## Target side: the forced command

`modules/nixos/services/remote-control.nix` is the contract every remote host
signs. It is enabled by any of `remotePowerOff`, `dotfilesSwitch`,
`remoteTailscale`, or a non-empty `remoteUnits`.

Run `hostctl status` on a managed host for a read-only JSON snapshot.
The host batches service states, reads the switch units together, and
reports uptime, generation, capabilities and optional Tailscale state.
The legacy verbs retain their output formats, including raw journal text.
If the old dispatcher refuses `status`, Wheatley uses individual reads for
five minutes before trying the new verb again. Hosts can roll out in either
order.

- **One key, one command.** `authorized_keys` holds
  `restrict,command="<dispatch>" <svcctl key>`: no PTY and no forwarding, and
  the client's command reaches the script only as `$SSH_ORIGINAL_COMMAND`.
- **Verbs exist only if enabled.** The dispatcher is a `case` statement
  generated per host. Disabled features have no branch, and anything else logs
  `remote-control: refused: ...` and exits 1.
- **No sudo.** polkit rules for user `remote-control` allow exactly the logind
  actions and unit verbs the dispatcher uses. Tailscale goes through two root
  oneshot units, because the CLI only obeys its operator.
- **No logind session.** A PAM rule skips `pam_systemd` for this user, so the
  polling logins don't start and stop `user@.service`.

| Enabled by | Verbs |
|---|---|
| `remotePowerOff` | `poweroff`, `reboot` |
| `dotfilesSwitch` | `switch`, `home-switch`, `system-test`, `upgrade`, `switch-status`, `switch-log`, `config-status`, `config-rebase TOKEN`, `config-push TOKEN`, `sessions`, `session-ticket TOOL UUID`, `processes`, `process-signal ACTION PID TOKEN`, `generations`, `diff N`, `compare A B`, `tags` |
| `remoteTailscale` | `tailscale-on`, `tailscale-off`, `tailscale-status` |
| `remoteUnits` | `start`, `stop`, `restart` or `status` `<unit>`, for each listed unit |

## Enforcement layers

From the outside in, each layer limits what the next can be asked to do. The
allowlist and polkit are each enforced twice: on wheatley and on the target.

| Layer | Enforced by | Rules out |
|---|---|---|
| Network reach | nginx on the LAN and tailnet | The internet |
| Socket permissions | `/run/svcctl.sock`: owner svcctl, group svcctl-api, mode 0660, created by `svcctl.socket` | Other unprivileged accounts reaching svcctl directly |
| Menu action login | `svcctl-ssh` keys with `restrict,command=` | Unlisted keys, shells, forwarding and commands outside the dashboard action list |
| Custom header | `X-Svcctl: 1` | Other websites driving the API |
| Login on the tailnet only | `geo $dashboard_tailnet`, then 403 in the rewrite phase | The password crossing the LAN in the clear (the dashboard is plain HTTP) |
| Basic auth | `auth_basic $dashboard_action_realm` on non-GET, config, sessions, processes, logs, terminals | Unauthenticated actions |
| Allowlist fixed at evaluation | Store JSON passed as `argv` | Naming an arbitrary unit, host or verb |
| Local polkit | Rules for user `svcctl` | Anything beyond the listed units, switch and reboot |
| Key pinning | `restrict,command=` | Shells, forwarding, other commands |
| Verb dispatcher | `case $SSH_ORIGINAL_COMMAND` | Verbs the host didn't enable |
| Remote polkit | Rules for user `remote-control` | Any other systemd or logind action |

The service unit runs with `ProtectSystem=strict`, `ProtectHome`,
`NoNewPrivileges`, `PrivateTmp`, `PrivateDevices`, and
`RestrictAddressFamilies=AF_UNIX AF_INET`. Host keys are checked with
`StrictHostKeyChecking=yes` against the system `known_hosts`, which comes from
`programs.ssh.knownHosts`. svcctl has no `known_hosts` of its own.

## Failure handling

- **Background threads restart.** Every poller runs under `supervised()`,
  which logs an exception's traceback and restarts the loop 5 s later. A
  failure can't freeze a tile's state for good. A host-page refresh clears its
  `refreshing` flag however it ends.
- **Unexpected request errors** are logged and answered with a JSON 500,
  rather than a dropped connection that nginx would turn into a bare 502.
- **A bad config** stops svcctl at startup with the list of problems. systemd
  retries it (`Restart=on-failure`) until its start limit.
- **Timeouts.** SSH calls time out after 20 s, or 60 s for reports and diffs.
  A connection is given up after 5 s. A connection whose host vanished
  silently is dropped within about 9 s by keepalives. Only reads retry after an ambiguous failure.

## Operating it

| | |
|---|---|
| Unit | `svcctl.service`, user and group `svcctl` (in `systemd-journal` when wheatley can switch itself). Its socket comes from `svcctl.socket`, which holds it across restarts, so requests made while svcctl restarts wait instead of failing |
| Logs | `journalctl -u svcctl`: access lines, tracebacks, 5xx causes |
| Runtime directory | `/run/svcctl`: shared SSH sockets (`ssh-%C`) and net-snmp's state |
| State directory | `/var/lib/svcctl`: `reports/`, `diffs/`, `addresses.json`. Safe to delete; it refills |
| Secrets | `svcctl/poweroff-ssh-key` (svcctl), `svcctl/htpasswd` (nginx), the SNMPv3 config |
| Environment | `SVCCTL_HOSTCTL`, `SVCCTL_TAG_COLLECT`, `SVCCTL_SNMP_CONF`, `STATE_DIRECTORY`, `RUNTIME_DIRECTORY` |
| Tests | `python3 -m unittest discover -s tests`, also run by `nix flake check` |

These status and usage checks need no login. Actions, config comparisons, process lists and
switch logs require it even from wheatley itself.

```sh
curl -s -H 'X-Svcctl: 1' http://localhost/api/svc/status | jq
curl -s -H 'X-Svcctl: 1' http://localhost/api/svc/usage | jq '.services[] | select(.unit == "svcctl.service")'
journalctl -u svcctl -g Traceback
```

To run a copy by hand, for example against a freshly built config, give it a
loopback port instead of `socket`:

```sh
d=$(mktemp -d)
STATE_DIRECTORY=$d RUNTIME_DIRECTORY=$d python3 svcctl.py 18099 <svcctl.json>
```

Or under socket activation, the way systemd runs it:

```sh
STATE_DIRECTORY=$d RUNTIME_DIRECTORY=$d systemd-socket-activate -l $d/s.sock \
  -E STATE_DIRECTORY -E RUNTIME_DIRECTORY -E PATH python3 svcctl.py socket <svcctl.json>
curl -s --unix-socket $d/s.sock -H 'X-Svcctl: 1' http://x/api/svc/status
```

Without the key argument it starts no SSH watchers, and remote actions answer
404 or 503.

Troubleshooting:

- **A tile is stuck on `unknown`.** Its machine hasn't been probed yet, or
  its remote poller hasn't had an answer. Check the journal for tracebacks.
- **A host is `down` but reachable.** Is it reachable by any of its `hosts`
  names from wheatley (`ping` as the `svcctl` user)? A host away from home
  needs Tailscale up.
- **`switching` forever.** The switch watcher polls only while the machine is
  `up`. If the machine stops answering mid-switch, the state updates when it
  answers again.
- **`refused` in a target's journal.** svcctl sent a verb the host didn't
  enable, which usually means the host needs a redeploy.

## Known limitations

- **Concurrent switch starts.** The four switch units exclude each other with
  `ExecCondition`, which two simultaneous starts can race. The coordinator
  serializes dashboard checkout actions per tile. A concurrent direct
  systemd start outside the dashboard can still race.
- **No read-only key.** The host pages read with the command key. A real
  boundary would be a second key pinned to a dispatcher that accepts only the
  report and `*-status` verbs.
- **Windows detection is passive.** After a restart of svcctl, a machine in
  Windows is found only once Windows' own traffic has put it in the ARP table,
  or once its LAN name has resolved since.
- **Power-off needs the LAN.** It logs in by the LAN name, so a machine away
  from home can't be powered off from the dashboard.
- **One `ping` process per probe.** The probes start `ping` rather than
  sending ICMP themselves.

## Source map

| File | Role |
|---|---|
| `modules/nixos/services/_hostctl.nix`, `host_status.py` | Generated command allowlist and host snapshot |
| `modules/nixos/homelab/dashboard/host_client.py`, `operations.py` | Transport, compatibility and checkout progress |
| `modules/nixos/homelab/dashboard/svcctl.py` | The daemon: config check, probes, pollers, HTTP API, actions |
| `modules/nixos/homelab/dashboard/processes.py` | Process snapshots, identity checks and signal delivery |
| `modules/nixos/services/dashboard-processes.nix` | Signal helper socket and capability boundary |
| `modules/nixos/homelab/dashboard/host_pages.py` | `/api/hosts/`: reports, diffs, deploy state, SNMP uptime |
| `modules/nixos/homelab/dashboard/controls.nix` | svcctl's config, unit, polkit rules and nginx locations |
| `modules/nixos/homelab/dashboard/_machines.nix` | What a tile's machine allows, and how to reach it |
| `modules/nixos/homelab/dashboard/hosts.nix` | The `pages` section, the host pages, `dotfiles-eval` |
| `modules/nixos/homelab/dashboard/tags.nix` | Collecting the generation tags remote switches export |
| `modules/nixos/homelab/dashboard/controls.js` | The dashboard's buttons |
| `modules/nixos/homelab/dashboard/config_graph.py` | Cached Git reports and combined commit graph |
| `modules/nixos/homelab/dashboard/host-page/` | Config and Manage pages |
| `modules/nixos/services/remote-control.nix` | The target side: forced command, polkit, PAM |
| `modules/nixos/services/dotfiles-switch.nix`, `_switch-status.nix`, `_host-report.nix` | The switch units and what reads them |
| `modules/home/desktop/waybar/wheatley.sh`, `rofi/.../wheatleymenu` | Clients outside the browser |
| `hosts/wheatley/system.nix` | The tiles, known hosts, terminal proxies |
| `tests/test_dashboard_hosts.py` | Unit tests |
