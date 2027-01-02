# dotfiles-switch.service: pull and switch, for the homelab dashboard
# (started locally by svcctl on wheatley, or over SSH through
# services/remote-control.nix). Pulls origin/master, rebasing any local
# commits onto it, builds and activates this host's system, then switches the
# primary user's home through the Justfile, as them, and every other user's
# of this host from root, through sudo. Like `just system-switch` it tags the
# generation and attempts a push after success. The dashboard host can
# publish missing tags if the host has no push access (see `finish`).
# dotfiles-upgrade.service also updates inputs, checks patches and cleans up
# old generations, skipping activation and cleanup if HEAD did not move.
#
# Builds, git and Home Manager run as the primary user in their own checkout;
# activation, switching other users and cleanup run as root through systemd’s
# `+` prefix rather than sudo, so the user gains no passwordless sudo from
# this.
#
# Each run keeps its status in its StateDirectory, for the dashboard
# (_switch-status.nix reads it): the stage it got to, its result, the reason
# it failed and the generation's tag.
#
# dotfiles-home-switch.service is the same run without the system: pull, then
# every user's home. dotfiles-system-test.service pulls if it can (see
# `testPull`), tests the checkout and switches every home, without committing,
# tagging or pushing. All four share a StateDirectory and report their kind in the latest status.
#
# Pushes use this host's deploy key alone (_deploy-key.nix), once
# my.services.dotfilesSwitch.deployKey.enable is set; without it the push is
# reported as failed.
#
# Each switch records the commit it built in `revisionsDir`, keyed by the
# system's store hash, for the dashboard's host pages (_host-report.nix); the
# Justfile's record-gen does the same for switches by hand. Kept out of the
# system itself (system.configurationRevision would do that) so a commit that
# doesn't change the config doesn't change the system either.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  user = config.my.host.primaryUser;
  repo = config.my.dotfiles.path;
  # The repo is public, so fetching anonymously over HTTPS needs no key.
  upstream = "https://github.com/eliseuv/dotfiles.git";
  # RuntimeDirectory: owned by `user`, gone after each run.
  systemLink = ''"$RUNTIME_DIRECTORY/system"'';
  inherit (config.my.services.dotfilesSwitch) revisionsDir tagsDir;
  keepTags = 20;
  deployKeyEnabled = config.my.services.dotfilesSwitch.deployKey.enable;
  deployKey = import ./_deploy-key.nix { inherit config pkgs; };

  # Runs one step of the unit as stage `name` of this run's status, keeping
  # its stderr for the finish step to find the reason in should it fail. A
  # step may name the reason itself, in $STATE_DIRECTORY/reason. The `+`
  # steps run it as root: status.json is replaced, never written in place,
  # so its owner doesn't matter.
  stage = pkgs.writeShellScript "dotfiles-switch-stage" ''
    set -uo pipefail
    name=$1
    shift
    if [ "$SWITCH_KIND" = upgrade ] && [ -e "$RUNTIME_DIRECTORY/unchanged" ]; then
      exit 0
    fi
    dir=$STATE_DIRECTORY
    status=$(jq --compact-output --arg run "$INVOCATION_ID" \
      'select(.invocation == $run)' "$dir/status.json" 2>/dev/null)
    if [ -z "$status" ]; then
      rm -f "$dir/reason" "$dir/skipped"
      status=$(jq --null-input --compact-output --arg run "$INVOCATION_ID" \
        --arg kind "$SWITCH_KIND" --argjson now "$(date +%s)" \
        '{invocation: $run, kind: $kind, started_at: $now}')
    fi
    jq --null-input --argjson status "$status" --arg stage "$name" \
      '$status + {stage: $stage}' > "$dir/status.json.new"
    mv --force "$dir/status.json.new" "$dir/status.json"
    rm -f "$dir/stderr"
    # stdout straight through, stderr through tee.
    exec 3>&1
    "$@" 2>&1 1>&3 3>&- | tee "$dir/stderr" >&2
    exit "''${PIPESTATUS[0]}"
  '';

  pull = pkgs.writeShellScript "dotfiles-switch-pull" ''
    set -euo pipefail
    fail() {
      echo "dotfiles-switch: $1" >&2
      echo "$1" > "$STATE_DIRECTORY/reason"
      exit 1
    }
    # A manual push may already hold the checkout when systemd starts us.
    exec 9<.
    ${pkgs.util-linux}/bin/flock -n 9 || fail "another config operation is in progress"
    # Another branch would be rebased onto master and built; switching
    # branches unattended could strand its work instead.
    branch=$(git symbolic-ref --quiet --short HEAD) || fail "detached HEAD, not on master"
    [ "$branch" = master ] || fail "on branch $branch, not master"
    if [ "$SWITCH_KIND" = upgrade ]; then
      # A terminal upgrade may already own the lock. New ones check this unit.
      exec 8>"$XDG_RUNTIME_DIR/dotfiles-upgrade.lock"
      flock -n 8 || fail "another upgrade is already running"
      git rev-parse HEAD > "$RUNTIME_DIRECTORY/before"
    fi
    # Uncommitted changes become a commit of their own, kept after the switch
    # for the user to amend or squash, so the build is always of a commit.
    # Untracked files stay as they are: the flake doesn't see them anyway.
    # --no-verify: an unattended snapshot mustn't fail on a hook.
    if ! git diff --quiet || ! git diff --cached --quiet; then
      [ "$SWITCH_KIND" != upgrade ] || fail "commit or stash tracked edits before upgrading"
      git add --update
      git commit --quiet --no-verify \
        --message "wip: uncommitted changes at dashboard switch on ${config.my.host.name}"
      echo "dotfiles-switch: committed uncommitted changes as $(git rev-parse --short HEAD)"
    fi
    git fetch ${upstream} master:refs/remotes/origin/master
    # Unlike the Justfile's pull, a failed rebase is fatal: carrying on would
    # build whatever happened to be checked out. Abort so the checkout isn't
    # left mid-rebase for the next run (or the user) to trip over; the local
    # commits, the one above included, are back as they were.
    if ! git rebase --quiet origin/master >&2; then
      conflicts=$(git diff --name-only --diff-filter=U | paste -sd, -)
      # Nothing to abort when the rebase refused to start (an untracked file
      # in the way, say).
      git rebase --abort 2>/dev/null || true
      [ -n "$conflicts" ] || fail "rebase onto origin/master failed, aborted"
      fail "rebase onto origin/master conflicts in $conflicts, aborted"
    fi
  '';

  # Best-effort, like `just system-test`: offline, a conflict or another
  # branch still tests the checkout as it is. Tracked edits are autostashed,
  # never committed.
  testPull = pkgs.writeShellScript "dotfiles-system-test-pull" ''
    set -euo pipefail
    skip() {
      echo "dotfiles-switch: $1, testing the checkout as it is" >&2
      exit 0
    }
    exec 9<.
    ${pkgs.util-linux}/bin/flock -n 9 || {
      echo "another config operation is in progress" | tee "$STATE_DIRECTORY/reason" >&2
      exit 1
    }
    branch=$(git symbolic-ref --quiet --short HEAD) || skip "detached HEAD, not on master"
    [ "$branch" = master ] || skip "on branch $branch, not master"
    git fetch ${upstream} master:refs/remotes/origin/master || skip "fetch failed"
    before=$(git rev-parse HEAD)
    if ! git rebase --quiet --autostash origin/master >&2; then
      git rebase --abort 2>/dev/null || true
      skip "rebase onto origin/master failed"
    fi
    # Git exits 0 when only reapplying the autostash conflicts, leaving
    # markers in the tree. Put the checkout back instead of building those.
    if [ -n "$(git diff --name-only --diff-filter=U)" ]; then
      git reset --quiet --hard "$before"
      git stash pop --quiet --index
      skip "tracked edits conflict with origin/master"
    fi
  '';

  updateInputs = pkgs.writeShellScript "dotfiles-upgrade-inputs" ''
    set -euo pipefail
    before=$(cat "$RUNTIME_DIRECTORY/before")
    git diff --quiet && git diff --cached --quiet || exit 1
    ${lib.getExe pkgs.just} upgrade
    after=$(git rev-parse HEAD)
    if [ "$before" = "$after" ]; then
      echo "upgrade: nothing changed, skipping switch"
      touch "$RUNTIME_DIRECTORY/unchanged"
    fi
  '';

  checkPatches = pkgs.writeShellScript "dotfiles-upgrade-patches" ''
    exec ${lib.getExe pkgs.just} patches-check
  '';

  # Keep root out of the checkout and its Justfile.
  clean = pkgs.writeShellScript "dotfiles-upgrade-clean" ''
    cd / || exit 1
    unset XDG_RUNTIME_DIR
    export HOME=/root USER=root LOGNAME=root
    exec ${lib.getExe pkgs.nh} clean all --keep 4 --no-gcroots
  '';

  build = pkgs.writeShellScript "dotfiles-switch-build" ''
    set -euo pipefail
    # Pin the revision before the long build. Later local commits must not
    # get published by this run.
    if [ "$SWITCH_KIND" = upgrade ]; then
      git diff --quiet && git diff --cached --quiet || exit 1
    fi
    if [[ $SWITCH_KIND = system || $SWITCH_KIND = upgrade ]]; then
      [ "$(git symbolic-ref --quiet HEAD)" = refs/heads/master ] || exit 1
      git rev-parse --verify refs/heads/master > "$RUNTIME_DIRECTORY/revision"
    fi
    nix build --out-link ${systemLink} \
      ".#nixosConfigurations.${config.my.host.name}.config.system.build.toplevel"
  '';

  # What `nh os switch` does once it has built.
  activate = pkgs.writeShellScript "dotfiles-switch-activate" ''
    set -euo pipefail
    # `+` keeps the unit's environment, user's HOME included; nix-env warns.
    export HOME=/root
    system=$(readlink -f ${systemLink})
    nix-env --profile /nix/var/nix/profiles/system --set "$system"
    exec "$system/bin/switch-to-configuration" switch
  '';

  # The test action leaves the system profile and boot entries alone.
  testActivate = pkgs.writeShellScript "dotfiles-system-test-activate" ''
    set -euo pipefail
    export HOME=/root
    system=$(readlink -f ${systemLink})
    exec "$system/bin/switch-to-configuration" test
  '';

  # Use the same revision for the report, generation tag and push.
  record = pkgs.writeShellScript "dotfiles-switch-record" ''
    set -euo pipefail
    system=$(basename "$(readlink -f ${systemLink})")
    cat "$RUNTIME_DIRECTORY/revision" > ${revisionsDir}/"''${system%%-*}"
  '';

  # After every run, successful or not: tags the generation when the system
  # built in this run is the profile (never for a home switch, which builds
  # none: its RuntimeDirectory has no system link), which a failed activation can leave it
  # as too. Always export the raw tag object to `tagsDir` for the
  # remote-control `tags` verb. Publishing that exact object keeps
  # its SHA, so a later `push --follow-tags` from this checkout is a no-op
  # rather than an `already exists` rejection. The newest `keepTags` stay.
  # Then completes the run's status.
  finish = pkgs.writeShellScript "dotfiles-switch-finish" ''
    set -uo pipefail
    # A skipped ExecCondition must not overwrite the other unit's status.
    if [ "''${SERVICE_RESULT:-}" = exec-condition ]; then exit 0; fi
    dir=$STATE_DIRECTORY
    tag=""
    built=$(readlink -f ${systemLink} 2>/dev/null)
    revision=$(cat "$RUNTIME_DIRECTORY/revision" 2>/dev/null)
    # A run started from an older definition of the unit may not have written
    # it; `record` keeps the same commit for the built system.
    if [ -z "$revision" ] && [ -n "$built" ]; then
      system=$(basename "$built")
      revision=$(cat ${revisionsDir}/"''${system%%-*}" 2>/dev/null)
    fi
    publish=false
    if [[ $SWITCH_KIND = system || ( $SWITCH_KIND = upgrade && ! -e $RUNTIME_DIRECTORY/unchanged ) ]]; then
      publish=true
    fi
    if $publish && [ -n "$built" ] && [ "$(readlink -f /nix/var/nix/profiles/system)" = "$built" ] \
      && tagged=$(SWITCH_REVISION="$revision" ${lib.getExe pkgs.just} tag-gen); then
      read -r tag outcome <<<"$tagged"
      echo "dotfiles-switch: $tag $outcome"
      mkdir -p ${tagsDir}
      if git cat-file tag "$tag" > "${tagsDir}/$tag.new"; then
        mv --force "${tagsDir}/$tag.new" "${tagsDir}/$tag"
        (cd ${tagsDir} && ls -1v | grep -v '\.new$' | head -n -${toString keepTags} | xargs -r rm --)
      else
        rm -f "${tagsDir}/$tag.new"
        echo "dotfiles-switch: couldn't export $tag" >&2
      fi
    fi

    status=$(jq --compact-output --arg run "$INVOCATION_ID" \
      'select(.invocation == $run)' "$dir/status.json" 2>/dev/null)
    [ -n "$status" ] || status=$(jq --null-input --compact-output --arg run "$INVOCATION_ID" '{invocation: $run}')
    result=''${SERVICE_RESULT:-unknown}
    message=""
    # systemd ends a oneshot with success when it drops the rest of its
    # command list, which it does when the switch re-executes it and the
    # running step's command line is no longer in the unit.
    stage=$(jq --raw-output '.stage // empty' <<<"$status")
    if [ "$SWITCH_KIND" = upgrade ] && [ "$result" = success ] && [ -e "$RUNTIME_DIRECTORY/unchanged" ]; then
      status=$(jq '.stage = "unchanged"' <<<"$status")
    elif [ "$result" = success ] && [ "$stage" != "$SWITCH_FINAL_STAGE" ]; then
      result=interrupted
      message="the run ended after ''${stage:-its start}, before $SWITCH_FINAL_STAGE; systemd dropped the remaining steps"
      echo "dotfiles-switch: $message" >&2
    fi
    push=""
    push_message=""
    if [ "$result" = success ] && $publish && [ -z "$revision" ]; then
      push=failed
      push_message="push failed: no revision recorded for this run"
      echo "dotfiles-switch: $push_message, switch succeeded" >&2
    elif [ "$result" = success ] && $publish; then
      # Only this host's deploy key, never the primary user's agent: the push
      # must work with nobody logged in. A missing key, rejected ref or
      # unreachable remote must not turn a successful switch into a failure.
      export GIT_TERMINAL_PROMPT=0
      refs=("$revision:refs/heads/master")
      if [ -n "$tag" ]; then
        refs+=("refs/tags/$tag:refs/tags/$tag")
      fi
      ${
        if deployKeyEnabled then
          ''
            export GIT_SSH_COMMAND=${lib.escapeShellArg deployKey.sshCommand}
            echo "dotfiles-switch: pushing ''${refs[*]} to ${deployKey.pushUrl}"
            if [ ! -r ${deployKey.keyPath} ]; then
              push=failed
              push_message="deploy key unreadable"
              echo "dotfiles-switch: ${deployKey.keyPath} is missing or unreadable" >&2
            else
              pushed=0
              out=$(timeout --kill-after=5s 30s git push --atomic --no-follow-tags ${deployKey.pushUrl} "''${refs[@]}" 2>&1) || pushed=$?
              [ -z "$out" ] || echo "$out" >&2
              if [ "$pushed" = 0 ]; then
                push=success
              else
                push=failed
                # Order matters: a refused key also ends in "failed to push".
                if [ "$pushed" = 124 ] || [ "$pushed" = 137 ] || grep -qiE 'could not resolve|timed out|connection (refused|closed|reset)|network is unreachable|no route to host' <<<"$out"; then
                  push_message="push failed: network"
                elif grep -qiE 'permission denied|host key verification failed|permission to .* denied|read-only|publickey' <<<"$out"; then
                  push_message="push failed: deploy key refused or not authorized"
                elif grep -qiE 'rejected|non-fast-forward|failed to update ref' <<<"$out"; then
                  push_message="push failed: remote rejected the refs"
                else
                  push_message="push failed"
                fi
              fi
            fi
          ''
        else
          ''
            push=failed
            push_message="no deploy key configured on this host"
          ''
      }
      if [ "$push" = success ]; then
        echo "dotfiles-switch: push succeeded"
      else
        echo "dotfiles-switch: $push_message, switch succeeded" >&2
      fi
    fi
    if [ "$result" != success ] && [ -z "$message" ]; then
      # The step's own reason, else the units activation couldn't start (it
      # exits 4 without an `error:` line), else the first error nix or git gave (an
      # evaluation error's first `error:` line is bare; its cause follows,
      # indented), else just how it ended.
      message=$(cat "$dir/reason" 2>/dev/null)
      [ -n "$message" ] || message=$(sed -n 's/^warning: \(the following units failed: \)/\1/p' \
        "$dir/stderr" 2>/dev/null | head -n 1)
      [ -n "$message" ] || message=$(grep --max-count=1 --extended-regexp \
        '^[[:space:]]*(error|fatal): .+' "$dir/stderr" 2>/dev/null | sed 's/^[[:space:]]*//')
      [ -n "$message" ] || message="$result (''${EXIT_STATUS:-?})"
    fi
    jq --null-input --argjson status "$status" --arg result "$result" \
      --arg push "$push" --arg push_message "$push_message" --arg message "''${message:0:500}" --arg tag "$tag" --argjson now "$(date +%s)" \
      '$status + {result: $result, push: ($push | if . == "" then null end), push_message: ($push_message | if . == "" then null end), message: ($message | if . == "" then null end), tag: ($tag | if . == "" then null end), finished_at: $now}' \
      > "$dir/status.json.new"
    mv --force "$dir/status.json.new" "$dir/status.json"
  '';

  # The Justfile's home-switch-others, for the service. The users come from
  # the same host list lib/ generates homeConfigurations from, so root never
  # evaluates the flake: libgit2 refuses a repo another user owns unless
  # root's git config lists it in safe.directory, which only shared hosts set
  # (core/dotfiles.nix). Each user evaluates it as themselves, through their
  # Home Manager safe.directory. A store script rather than `just`, so root
  # runs nothing from the checkout.
  otherUsers = lib.remove user config.my.host.users;

  inherit (import ./_switches.nix) units;
  # Oneshot units remain "activating" throughout their work.
  notRunning =
    kind:
    let
      others = lib.remove units.${kind} (lib.attrValues units);
    in
    pkgs.writeShellScript "dotfiles-switch-not-running" ''
      for unit in ${lib.escapeShellArgs others}; do
        state=$(${config.systemd.package}/bin/systemctl show --property=ActiveState --value "$unit.service")
        if [[ $state != inactive && $state != failed ]]; then
          echo "dotfiles-switch: $unit.service is busy or unavailable, skipped" >&2
          # Not status.json, which the run holding the units is writing.
          echo "${units.${kind}}.service skipped: $unit.service was busy or unavailable" \
            > "$STATE_DIRECTORY/skipped"
          exit 1
        fi
      done
    '';

  homeSwitchSelf = pkgs.writeShellScript "dotfiles-switch-home" ''
    exec ${lib.getExe pkgs.just} home-switch-self
  '';

  # Each unit's steps, run in order, stopping at the first failure. `root`
  # steps run with systemd's `+`.
  steps =
    let
      home = [
        {
          name = "home";
          script = homeSwitchSelf;
        }
      ]
      ++ lib.optional (otherUsers != [ ]) {
        name = "home-others";
        script = homeSwitchOthers;
        root = true;
      };
      # record before activating: a failed activation has already made the
      # new system the profile, and often the running one.
      activation = [
        {
          name = "build";
          script = build;
        }
        {
          name = "record";
          script = record;
        }
        {
          name = "activate";
          script = activate;
          root = true;
        }
      ]
      ++ home;
    in
    {
      system = [
        {
          name = "pull";
          script = pull;
        }
      ]
      ++ activation;
      upgrade = [
        {
          name = "pull";
          script = pull;
        }
        {
          name = "update";
          script = updateInputs;
        }
        {
          name = "patches";
          script = checkPatches;
        }
      ]
      ++ activation
      ++ [
        {
          name = "clean";
          script = clean;
          root = true;
        }
      ];
      test = [
        {
          name = "pull";
          script = testPull;
        }
        {
          name = "build";
          script = build;
        }
        {
          name = "test";
          script = testActivate;
          root = true;
        }
      ]
      ++ home;
      home = [
        {
          name = "pull";
          script = pull;
        }
      ]
      ++ home;
    };

  # The units run their steps through these fixed paths, never store paths.
  # Activation re-executes systemd, which resumes a running unit's command
  # list only if the command it is running is still in the unit, path and
  # arguments alike. A store path would change with the step's script, so
  # the first switch onto a changed step would end the run after activating.
  # Through /etc the commands stay the same, and the steps after activation
  # run the new generation's scripts.
  etcDir = "dotfiles-switch";
  stagePath = "/etc/${etcDir}/stage";
  stepPath = kind: name: "/etc/${etcDir}/${units.${kind}}/${name}";
  stepsEtc = lib.listToAttrs (
    lib.concatMap (
      kind:
      map (
        step: lib.nameValuePair "${etcDir}/${units.${kind}}/${step.name}" { source = step.script; }
      ) steps.${kind}
    ) (lib.attrNames steps)
  );

  switchService =
    {
      kind,
      description,
    }:
    {
      inherit description;
      # Switching would otherwise restart the very unit doing the switch.
      restartIfChanged = false;
      environment = {
        SWITCH_KIND = kind;
        # For finish to tell a complete run from one systemd cut short.
        SWITCH_FINAL_STAGE = (lib.last steps.${kind}).name;
      };
      path = [
        config.nix.package
        # `sh` for just's recipes.
        pkgs.bash
        pkgs.coreutils
        pkgs.git
        pkgs.openssh
        pkgs.jq
        pkgs.nh
        # For the Justfile's tag-gen.
        config.system.build.nixos-rebuild
        pkgs.hostname
        pkgs.nvd
        pkgs.ripgrep
        pkgs.sd
      ]
      ++ lib.optionals (kind == "upgrade") [
        pkgs.gh
        pkgs.gnused
        pkgs.util-linux
        pkgs.gawk
        pkgs.rsync
        config.systemd.package
      ];
      serviceConfig = {
        Type = "oneshot";
        User = user;
        WorkingDirectory = repo;
        RuntimeDirectory = units.${kind};
        # The run's status, for _switch-status.nix; read by remote-control
        # and svcctl. Shared by all four units.
        StateDirectory = "dotfiles-switch";
        StateDirectoryMode = "0755";
        ExecCondition = notRunning kind;
        ExecStart = map (
          step:
          "${lib.optionalString (step.root or false) "+"}${stagePath} ${step.name} ${stepPath kind step.name}"
        ) steps.${kind};
        # `-`: tagging and pushing never turn a switch into a failure.
        ExecStopPost = "-${finish}";
      };
    };
  homeSwitchOthers = pkgs.writeShellScript "dotfiles-switch-home-others" ''
    set -euo pipefail
    for other in ${lib.escapeShellArgs otherUsers}; do
      # Lets Home Manager restart their services and write dconf live when
      # they are logged in.
      runtime=/run/user/$(id -u "$other")
      session=()
      [ -d "$runtime" ] && session=(XDG_RUNTIME_DIR="$runtime" DBUS_SESSION_BUS_ADDRESS="unix:path=$runtime/bus")
      echo "dotfiles-switch: home of $other"
      /run/wrappers/bin/sudo -u "$other" -H env PATH="$PATH" "''${session[@]}" \
        ${lib.getExe pkgs.nh} home switch ${repo} --configuration "$other@${config.my.host.name}"
    done
  '';
in
{

  config = lib.mkIf config.my.services.dotfilesSwitch.enable {

    # The test and the switch both activate the user's checkout as root. Only
    # opt in on hosts where the primary user is already trusted to administer
    # the machine.
    security.polkit.extraConfig =
      let
        cfg = config.my.services.dotfilesSwitch;
        allowedUnits =
          lib.optional cfg.allowPrimaryUserTest "${units.test}.service"
          ++ lib.optional cfg.allowPrimaryUserSwitch "${units.system}.service";
      in
      lib.mkIf (allowedUnits != [ ]) ''
        polkit.addRule(function (action, subject) {
          if (
            action.id == "org.freedesktop.systemd1.manage-units" &&
            subject.user == ${builtins.toJSON user} &&
            ${builtins.toJSON allowedUnits}.indexOf(action.lookup("unit")) >= 0 &&
            action.lookup("verb") == "start"
          ) {
            return polkit.Result.YES;
          }
        });
      '';

    # Written by the primary user (here and by hand), read by anyone:
    # host-report runs as remote-control, or as svcctl on the dashboard host.
    systemd.tmpfiles.rules = [ "d ${revisionsDir} 0755 ${user} - -" ];

    # The host's deploy key, for both unattended pushes (_deploy-key.nix).
    # Readable by the primary user alone, whose services push.
    sops.secrets = lib.mkIf config.my.services.dotfilesSwitch.deployKey.enable {
      ${deployKey.secret} = {
        owner = user;
        mode = "0400";
      };
    };

    # Only the dashboard agent can request a comparison or a confirmed push.
    # The checkout and deploy key stay with the primary user.
    systemd.sockets.dashboard-config = {
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = "/run/dashboard-config.sock";
        SocketUser = if config.my.homelab.enable then "svcctl" else "remote-control";
        SocketMode = "0600";
        Accept = true;
        MaxConnections = 4;
      };
    };
    systemd.services."dashboard-config@" = {
      description = "Compare, rebase or push the host configuration";
      path = [
        pkgs.git
        pkgs.openssh
        config.systemd.package
      ];
      # Without them config_push.py refuses to push at all.
      environment = {
        SWITCH_REGISTRY = "${../homelab/dashboard/switches.json}";
      }
      // lib.optionalAttrs config.my.services.dotfilesSwitch.deployKey.enable {
        DOTFILES_PUSH_URL = deployKey.pushUrl;
        DOTFILES_PUSH_SSH = deployKey.sshCommand;
        DOTFILES_PUSH_KEY = deployKey.keyPath;
      };
      serviceConfig = {
        User = user;
        WorkingDirectory = repo;
        ExecStart = "${lib.getExe pkgs.python3} -I ${../homelab/dashboard/config_push.py} serve ${config.my.host.name}";
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
        RuntimeMaxSec = 45;
        NoNewPrivileges = true;
        PrivateTmp = true;
      };
    };

    environment.etc = stepsEtc // {
      "${etcDir}/stage".source = stage;
    };

    systemd.services.${units.system} = switchService {
      kind = "system";
      description = "Pull the dotfiles and switch to them";
    };

    systemd.services.${units.upgrade} = lib.mkMerge [
      (switchService {
        kind = "upgrade";
        description = "Update flake inputs and upgrade the system and homes";
      })
      (
        let
          uid = toString config.users.users.${user}.uid;
        in
        {
          requires = [ "user@${uid}.service" ];
          after = [ "user@${uid}.service" ];
          environment = {
            XDG_RUNTIME_DIR = "/run/user/${uid}";
            GIT_TERMINAL_PROMPT = "0";
            GH_PROMPT_DISABLED = "1";
          };
        }
      )
    ];

    systemd.services.${units.test} = switchService {
      kind = "test";
      description = "Test the local NixOS configuration and switch every user's home";
    };

    systemd.services.${units.home} = switchService {
      kind = "home";
      description = "Pull the dotfiles and switch every user's home to them";
    };

  };

}
