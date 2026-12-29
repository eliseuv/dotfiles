# Best-effort `git pull --rebase`, so a recipe that commits or pushes starts
# from the remote's tip. Failure (offline, dirty tree, conflicts) is not fatal.
[private]
pull:
    # The unattended upgrade already synced over HTTPS before updating inputs.
    -if [ "${SWITCH_KIND:-}" != upgrade ]; then git pull --rebase; fi

# A bare `update` or one naming aven also moves aven to its newest release
# (see bump-aven); a failed lookup (offline) only skips that.
# Update flake inputs (all, or those named) and commit the lock
update *inputs: pull
    #!/usr/bin/env bash
    set -euo pipefail
    flake_before=$(sha256sum flake.nix)
    case " {{inputs}} " in
        "  "|*" aven "*) {{just_executable()}} bump-aven || echo "update: aven bump skipped" >&2 ;;
    esac
    nix flake update {{inputs}} --verbose
    git restore --staged .
    git add flake.lock
    [ "$flake_before" = "$(sha256sum flake.nix)" ] || git add flake.nix
    if git diff --cached --quiet; then
        echo "update: nothing to update"
        exit 0
    fi
    git commit --message "[flake] update {{inputs}}"

# Choose the nixpkgs source of a top-level Home Manager package
[positional-arguments]
home-package-source package source:
    python3 scripts/home-package-source.py "$@"

# Compare temporary Home Manager pins against the current lockfile
home-package-pins:
    python3 scripts/home-package-source.py review

# Compare locked unstable with the latest upstream unstable and master versions
[positional-arguments]
package-versions package:
    python3 scripts/home-package-source.py --versions "$@"

# Point the aven input at the newest release. The URL is versioned because a
# moving `latest` URL changes underneath the lock's narHash; the lock itself
# is refreshed by `update`. No-op when already on the newest tag.
# Point the aven flake input at its newest release
bump-aven:
    #!/usr/bin/env bash
    set -euo pipefail
    latest=$(gh release view --repo raine/aven --json tagName --jq .tagName)
    current=$(rg -o 'releases/download/(v[0-9.]+)/aven-nix' -r '$1' --no-line-number flake.nix)
    if [ "$latest" = "$current" ]; then
        echo "bump-aven: already on $latest, skipping"
        exit 0
    fi
    sed -i "s#releases/download/$current/aven-nix#releases/download/$latest/aven-nix#" flake.nix
    echo "bump-aven: $current -> $latest"

# Tag HEAD as the current generation, `<host>-<generation>`, and print the
# tag's name and whether it was `created` or already `exists`. Shared with
# dotfiles-switch.service, which supplies the revision it built.
[private]
tag-gen:
    #!/usr/bin/env bash
    set -euo pipefail
    gen="$(nixos-rebuild list-generations | rg "True$" | sd '^(\d+)\W+\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\W+([\w\.]+)\W+([\w\.]+).+True$' '$1 NixOS $2 Linux $3')"
    tag="$(hostname)-${gen%% *}"
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
        # A switch that lands on the same generation (nothing to activate)
        # re-runs this; the generation is already tagged, so no-op.
        echo "$tag exists"
    else
        git tag --annotate "$tag" "${SWITCH_REVISION:-HEAD}" \
            --message "$(hostname) @ ${gen}" \
            --message "$(ls -dv1 /nix/var/nix/profiles/system-*-link | tail -2 | xargs -r nvd diff)"
        echo "$tag created"
    fi

# Tag the current system generation and push commits and tags
commit-gen:
    #!/usr/bin/env bash
    set -euo pipefail
    git diff --quiet && git diff --cached --quiet || \
        (echo "commit-gen: uncommitted changes present, commit before switching" >&2 && exit 1)
    # Not `read < <(...)`: a failed tag-gen would go unnoticed.
    tagged=$({{just_executable()}} tag-gen)
    read -r tag outcome <<<"$tagged"
    # Still push when the tag already exists: a dashboard switch may have
    # created it without managing to push it.
    [ "$outcome" = exists ] && echo "commit-gen: $tag already exists, generation unchanged"
    # A user without push access (dani on chell) keeps the tag local; the
    # next push by someone with access carries it along, as --follow-tags
    # pushes every missing annotated tag reachable from what it pushes. Any
    # other failure (network, non-fast-forward) still stops the switch.
    if ! out="$(git push --follow-tags 2>&1)"; then
        echo "$out" >&2
        if echo "$out" | rg -q 'Permission denied \(publickey\)|Permission to \S+ denied'; then
            echo "commit-gen: no push access, $tag kept local" >&2
            exit 0
        fi
        exit 1
    fi
    echo "$out"

# Record the commit the newest system was built from, for the homelab
# dashboard's host pages (as dotfiles-switch.service does; see
# modules/nixos/services/dotfiles-switch.nix). Before commit-gen, which stops
# at uncommitted changes, so a switch from a dirty tree is still recorded, as
# such. A no-op on hosts without the directory (no dotfilesSwitch).
[private]
record-gen:
    #!/usr/bin/env bash
    set -euo pipefail
    dir=/var/lib/dotfiles-revisions
    [ -d "$dir" ] || exit 0
    system=$(basename "$(readlink -f /nix/var/nix/profiles/system)")
    rev=$(git rev-parse HEAD)
    git diff --quiet HEAD || rev="$rev-dirty"
    echo "$rev" > "$dir/${system%%-*}"

# Prompt for sudo up front and keep the timestamp fresh for as long as this
# `just` process lives, so the elevation inside `nh os switch` and `gc` (which
# can land well past sudo's 5 min timeout on a long build) doesn't prompt again.
[private]
sudo-keepalive:
    @sudo -v
    @while kill -0 $PPID 2>/dev/null; do sudo -n -v; sleep 60; done &

# Delete old generations, keeping the newest `keep`, and collect garbage
gc keep='4': sudo-keepalive
    nh clean all --keep {{keep}} --no-gcroots

# Print the derivation path of every system and home configuration. A
# structure-only refactor should leave this output unchanged; diff it
# against a snapshot taken before the change.
# ledger-web is stubbed out: its source is fetched from a repo that only
# exists on wheatley (see README's "Deploying Local Services"), so without
# the stub wheatley can't be evaluated anywhere else.
# Print the derivation path of every system and home configuration
eval-all:
    #!/usr/bin/env bash
    set -euo pipefail
    nix eval --json .#nixosConfigurations --apply '
      builtins.mapAttrs (_: c:
        let
          stub = { bin = c.pkgs.emptyDirectory; webUi = c.pkgs.emptyDirectory; };
          stubbed =
            if c.options ? homelab.ledger.package then
              c.extendModules { modules = [ { homelab.ledger.package = c.pkgs.lib.mkForce stub; } ]; }
            else
              c;
        in
        stubbed.config.system.build.toplevel.drvPath)' | jq -S .
    nix eval --json .#homeConfigurations --apply 'builtins.mapAttrs (_: c: c.activationPackage.drvPath)' | jq -S .

# Regenerate PATCHES.md from my.patches. New patch files must be tracked
# (git add) first, or the flake doesn't see them.
# Regenerate PATCHES.md from my.patches
patches:
    #!/usr/bin/env bash
    set -euo pipefail
    cat "$(nix build --no-link --print-out-paths .#patches-index)" > PATCHES.md
    git add --intent-to-add PATCHES.md

# Check PATCHES.md, the patch files and their in-place markers agree
patches-check:
    nix build --no-link .#checks.x86_64-linux.patches-index

# `up` refuses unless it repeats every non-default setting, and the operator
# (my.services.tailscale's extraSetFlags) is one; sudo for the non-operator.
# Bring Tailscale up and show its status
vpn:
    sudo tailscale up --operator="$(tailscale debug prefs | jq -r .OperatorUser)"
    tailscale status

# Switch every user's Home Manager configuration on this host
home-switch: home-switch-self (home-switch-others)

[private]
home-switch-self:
    nh home switch .

# Switch every <user>@<host> home of this host but `except`'s, through sudo,
# so a shared host's other users never have to run Home Manager themselves.
# dotfiles-switch.service does the same with its own script.
# nh is resolved to its store path: the other user can't read this one's
# home, where it is installed. The user's runtime dir, when they are logged
# in, lets Home Manager restart their services and write dconf live.
[private]
home-switch-others except=env('USER'):
    #!/usr/bin/env bash
    set -euo pipefail
    host=$(uname -n)
    others=$(nix eval --json .#homeConfigurations --apply builtins.attrNames \
        | jq -r --arg host "$host" --arg except "{{except}}" \
            '.[] | select(endswith("@" + $host) and (startswith($except + "@") | not))')
    [ -n "$others" ] || exit 0
    nh=$(readlink -f "$(command -v nh)")
    for config in $others; do
        user=${config%@*}
        runtime=/run/user/$(id -u "$user")
        session=()
        [ -d "$runtime" ] && session=(XDG_RUNTIME_DIR="$runtime" DBUS_SESSION_BUS_ADDRESS="unix:path=$runtime/bus")
        echo "home-switch-others: $config"
        sudo -u "$user" -H env PATH="$PATH" "${session[@]}" "$nh" home switch . --configuration "$config"
    done

# Record, tag and push the generation, switch homes, then gc
after-switch: record-gen commit-gen home-switch gc

# Both would rebase and build the same checkout at once.
[private]
no-service-switch:
    @units=$(jq -er '.[] | .unit + ".service"' modules/nixos/homelab/dashboard/switches.json) || exit 1; \
    ! systemctl show --property=ActiveState --value $units | grep -Ex 'activating|active|deactivating' || \
        (echo "a dashboard switch or test is running, wait for it" >&2 && exit 1)

# Activate the system without a boot entry, then switch homes
system-test: no-service-switch pull sudo-keepalive && home-switch
    nh os test .

# Switch the system and homes, then tag the generation and gc
system-switch: no-service-switch pull sudo-keepalive && after-switch
    git diff -U0 '*.nix'
    nh os switch .

# Build the system for next boot, switch homes, tag and gc
system-boot: no-service-switch pull sudo-keepalive && after-switch
    git diff -U0 '*.nix'
    nh os boot .

# The baseline HEAD is taken before update's own pull, so commits pulled
# from another host count as a change too; only when neither the pull nor
# the lock brought anything is the switch skipped.
# Regular full update: lock all inputs, check patches, switch system + homes
upgrade:
    #!/usr/bin/env bash
    set -euo pipefail
    # One upgrade at a time per user (a second click on the waybar module, a
    # second terminal); both would rebase and build the same checkout. Taken
    # before upgrade-run's dependencies, so a refused run never asks for sudo.
    # --close: only flock holds the lock, not upgrade-run's children, or
    # sudo-keepalive's background loop would hold it for up to 60s after.
    # The dashboard unit owns the pull, patch check, activation and cleanup.
    # Only the input update runs here in that case, without interactive sudo.
    runner=upgrade-run
    if [ "${SWITCH_KIND:-}" = upgrade ]; then runner=upgrade-inputs; fi
    status=0
    flock --nonblock --close --conflict-exit-code 75 \
        "${XDG_RUNTIME_DIR:-/tmp}/dotfiles-upgrade.lock" \
        {{just_executable()}} "$runner" || status=$?
    [ "$status" -ne 75 ] || echo "upgrade: another upgrade is already running" >&2
    exit "$status"

[private]
upgrade-run: no-service-switch sudo-keepalive
    #!/usr/bin/env bash
    set -euo pipefail
    # commit-gen refuses a dirty tree, but only after the switch; fail first.
    git diff --quiet && git diff --cached --quiet || \
        { echo "upgrade: uncommitted changes present, commit first" >&2; exit 1; }
    before=$(git rev-parse HEAD)
    {{just_executable()}} upgrade-inputs
    if [ "$before" = "$(git rev-parse HEAD)" ]; then
        echo "upgrade: nothing changed, skipping switch"
        exit 0
    fi
    {{just_executable()}} patches-check
    {{just_executable()}} system-switch

[private]
upgrade-inputs:
    #!/usr/bin/env bash
    set -euo pipefail
    {{just_executable()}} update
    # The waybar flake module caches its count for 8h; the lock just
    # changed (or was found current), so have it re-check now. Absent on
    # hosts without the desktop.
    waybar_check="$HOME/.config/waybar/scripts/check_flake_updates.sh"
    [ ! -x "$waybar_check" ] || "$waybar_check" --refresh

# Pin a locally-packaged service (pkgs/<pkg>/pin.json) to the current HEAD
# of the repo it points at, and commit that. No-op when already pinned
# there, so re-running after a partial failure is safe.
# Pin a local service package to its repo's HEAD and commit
pin-service pkg: pull
    #!/usr/bin/env bash
    set -euo pipefail
    pin="pkgs/{{pkg}}/pin.json"
    url="$(jq -r .url "$pin")"
    rev="$(git -C "${url#file://}" rev-parse HEAD)"
    if [ "$rev" = "$(jq -r .rev "$pin")" ]; then
        echo "pin-service: {{pkg}} already pinned at $rev, skipping"
        exit 0
    fi
    jq --arg rev "$rev" '.rev = $rev' "$pin" > "$pin.tmp"
    mv -f "$pin.tmp" "$pin"
    git restore --staged .
    git add "$pin"
    git commit --message "[pkgs] pin {{pkg}} ${rev:0:7}"

# Pick up a just-pushed commit for a locally-packaged service (see
# pkgs/<pkg>/default.nix and README's "local homebrew projects" pattern)
# and switch this host onto it. Run on the target host itself, after
# `git push <host-remote> <branch>` in the service's own repo. `nh os
# switch` needs a real sudo prompt, so over ssh use `-t` (no askpass
# helper is configured): ssh -t <host> -- dj deploy-service <pkg>.
# Usage: dj deploy-service ledger-web
# Pin a local service to its repo's HEAD and switch this host
deploy-service pkg:
    {{just_executable()}} pin-service {{pkg}}
    {{just_executable()}} system-switch

# Fetch a Claude Code release manifest (default: latest) for the
# manifestOverride escape hatch in modules/home/core/shell/ai/claude.nix. git-adds it
# because flakes can't see untracked files.
# Fetch a Claude Code release manifest for manifestOverride
pin-claude-code version='':
    #!/usr/bin/env bash
    set -euo pipefail
    base="https://downloads.claude.ai/claude-code-releases"
    version="{{version}}"
    [ -n "$version" ] || version="$(curl -fsSL "$base/latest")"
    out="modules/home/core/shell/ai/claude-code-manifest.json"
    curl -fsSL "$base/$version/manifest.zst.json" --output "$out"
    git add "$out"
    echo "pin-claude-code: wrote $version to $out; set manifestOverride = ./claude-code-manifest.json"

# Accept password logins over ssh for a while, so a new client can
# `ssh-copy-id` this host; Ctrl-C ends it early. sshd_config is a
# read-only store path, so rather than rebuild, the regular sshd is
# stopped and a foreground one takes its place with password auth
# overridden on the command line (which wins over the config file).
# KillMode=process keeps existing sessions alive across the stop, so this
# is safe to run over ssh; the trap brings the regular sshd back however
# this exits.
# Temporarily accept SSH password logins, to allow ssh-copy-id
ssh-allow-password duration='5m':
    #!/usr/bin/env bash
    set -euo pipefail
    sudo -v
    trap 'sudo systemctl start sshd.service' EXIT
    sudo systemctl stop sshd.service
    echo "ssh-allow-password: accepting passwords for {{duration}}, Ctrl-C to stop early"
    status=0
    sudo timeout {{duration}} "$(command -v sshd)" -D -e -f /etc/ssh/sshd_config \
        -o PasswordAuthentication=yes -o KbdInteractiveAuthentication=yes || status=$?
    # 124: timed out, 130/143: interrupted; both are the intended way out.
    case "$status" in 0|124|130|143) ;; *) exit "$status" ;; esac
