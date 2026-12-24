---
name: ntfy-watch
description: Watch a process or a condition from the background and send the user a phone notification (ntfy) when the process exits or the condition becomes true, even after the agent session has closed. Use when the user wants to be notified, pinged or told on their phone when something finishes or happens - a build, download, deploy, CI run, a host coming back, a file appearing - while they are away. Also to list or stop such watches.
---

# ntfy-watch

`ntfy-watch` starts a systemd user unit that does the waiting and sends the
notification. Nothing depends on this session once it has started, so never
wait for it, poll it, or replace it with the agent's own background tasks or
timers: those end with the session.

## 1. Pick the form

**A process that is already running.** Find its pid (`pgrep -af <name>`) and
make sure it is the right one: the long-lived parent, not a short-lived child
or the `pgrep` itself. Ask only if several match and the request doesn't settle
it.

```sh
ntfy-watch pid -m "Backup finished on $(uname -n)" 12345
```

It knows that the process exited, not whether it succeeded, so don't word the
message as success. If the outcome matters, watch for its result with `until`.

**Anything else.** A bash predicate, as one quoted argument, that exits 0 once
the thing has happened:

```sh
ntfy-watch until -m "wheatley is back" -i 1m 'ping -c1 -W2 wheatley'
ntfy-watch until -m "Export is ready" 'test -s /home/evf/export.csv'
ntfy-watch until -m "nginx stopped" '! systemctl is-active --quiet nginx'
```

**Something not started yet** that should outlive the session: a process the
agent starts may be killed with it. Start it as its own unit, then watch for
its result:

```sh
systemd-run --user --unit=big-build --same-dir --setenv=PATH="$PATH" \
  -p RemainAfterExit=yes bash -c 'just build'
ntfy-watch until -m "Build ended" \
  '[[ $(systemctl --user show -P SubState big-build) =~ ^(exited|failed|dead)$ ]]'
```

## 2. Write the predicate

- **Read-only and quick.** It runs on every interval, and is killed after 60
  seconds.
- **Fail closed.** An error must not look like the event. `! curl …` is true
  when the network drops; test for the positive evidence instead.
- **Cover failure too.** For work that can fail, match every final state, not
  just success, or the user hears nothing until the timeout.
- **Self-contained.** It gets this shell's working directory and `PATH`, but no
  other variables. Never put a secret in it: command lines are readable by
  other processes.
- **Easy on remote services.** Use an interval of a minute or more for APIs.

Exercise its parts once by hand first. `ntfy-watch` refuses a predicate that is
already true or whose command doesn't exist, but can't tell one that will never
become true.

## 3. Options

| Option | Default | |
|---|---|---|
| `-m`, `--message` | generated | what the phone shows: name the thing and the host, readable without this conversation |
| `-i`, `--interval` | `30s` | time between checks |
| `-t`, `--timeout` | `24h` | sends "Gave up waiting" when it runs out; raise it for longer waits |

Messages go through the public ntfy.sh server: no secrets or private details.

## 4. Report

Say what is being watched, the timeout and the unit name, and that a reboot
ends the watch without a notification. A machine that is asleep notifies only
once it wakes. Don't send a test notification unless asked.

## Existing watches

```sh
systemctl --user list-units 'ntfy-watch-*'
journalctl --user -u <unit>
systemctl --user stop <unit>      # ends it without a notification
```
