# The same fixed verb grammar for local calls and the SSH forced command.
# The caller supplies only the capabilities allowed to this principal.
{
  config,
  lib,
  pkgs,
  units,
  reboot,
  poweroff ? false,
  switch,
  tailscaleUnits ? { },
}:
let
  services = config.my.services;
  systemctl = "${config.systemd.package}/bin/systemctl";
  switches = import ./_switches.nix;
  tailscale = lib.getExe config.services.tailscale.package;
  hostReport = lib.getExe (
    import ./_host-report.nix {
      inherit pkgs;
      inherit (services.dotfilesSwitch) revisionsDir;
    }
  );
  switchStatus = lib.getExe (
    import ./_switch-status.nix {
      inherit pkgs;
      systemd = config.systemd.package;
    }
  );
  exportedTags = pkgs.writeShellScript "remote-control-tags" ''
    set -euo pipefail
    shopt -s nullglob
    for file in ${services.dotfilesSwitch.tagsDir}/*; do
      [[ $file == *.new ]] && continue
      ${lib.getExe pkgs.jq} --null-input --arg name "$(basename "$file")" --rawfile object "$file" \
        '{$name, $object}'
    done | ${lib.getExe pkgs.jq} --slurp .
  '';
  statusConfig = pkgs.writeText "hostctl-status.json" (
    builtins.toJSON {
      inherit units systemctl;
      switchStatus = if switch then switchStatus else null;
      tailscale = if tailscaleUnits != { } then tailscale else null;
      capabilities =
        lib.optional reboot "reboot"
        ++ lib.optional poweroff "poweroff"
        ++ lib.optional (tailscaleUnits != { }) "tailscale"
        ++ lib.optionals switch (
          (map (op: op.action) (lib.attrValues switches.operations))
          ++ [
            "config-status"
            "config-rebase"
            "config-push"
            "generations"
            "sessions"
            "processes"
          ]
        );
    }
  );
in
pkgs.writeShellScriptBin "hostctl" ''
  command="$*"
  case "$command" in
  status)
    exec ${lib.getExe pkgs.python3} -I ${./host_status.py} ${statusConfig}
    ;;
  ${lib.optionalString poweroff ''
    poweroff) exec ${systemctl} --no-block --check-inhibitors=no poweroff ;;
  ''}
  ${lib.optionalString reboot ''
    reboot) exec ${systemctl} --no-block --check-inhibitors=no reboot ;;
  ''}
  ${lib.optionalString switch ''
    # The status before this run, so the dashboard can tell the last run
    # from the one this starts.
    ${lib.concatMapStrings (op: ''
      ${op.action})
        ${switchStatus} || exit 1
        exec ${systemctl} start --no-block ${op.unit}.service
        ;;
    '') (lib.attrValues switches.operations)}
    config-status|config-push\ *|config-rebase\ *)
      if [[ $command == config-status || $command =~ ^config-(push|rebase)\ [a-f0-9]{64}$ ]]; then
        exec ${lib.getExe pkgs.python3} -I ${../homelab/dashboard/config_push.py} "$command"
      fi
      exit 1
      ;;
    sessions|session-ticket\ *)
      if [[ $command == sessions || $command =~ ^session-ticket\ (codex|claude)\ [a-f0-9-]{36}$ ]]; then
        exec ${lib.getExe pkgs.python3} -I ${../homelab/dashboard/agent_sessions.py} "$command"
      fi
      exit 1
      ;;
    processes) exec ${lib.getExe pkgs.python3} -I ${../homelab/dashboard/processes.py} processes ;;
    process-signal\ *)
      if [[ $command =~ ^process-signal\ (TERM|KILL)\ ([1-9][0-9]{0,6})\ ([a-f0-9]{64})$ ]]; then
        exec ${lib.getExe pkgs.python3} -I ${../homelab/dashboard/processes.py} process-signal "''${BASH_REMATCH[@]:1}"
      fi
      exit 1
      ;;
    switch-status) exec ${switchStatus} ;;
    switch-log) exec ${config.systemd.package}/bin/journalctl --quiet --no-pager --boot ${
      lib.concatMapStringsSep " " (unit: "--unit=${unit}") switches.services
    } --lines=300 --output=short-iso ;;
    compare\ *)
      if [[ $command =~ ^compare\ ([0-9]+)\ ([0-9]+)$ ]]; then
        exec ${hostReport} compare "''${BASH_REMATCH[1]}" "''${BASH_REMATCH[2]}"
      fi
      exit 1
      ;;
    generations) exec ${hostReport} generations ;;
    # The generation tags dotfiles-switch exported, as
    # [{name, object}] with each raw tag object, for the dashboard host to
    # publish.
    tags) exec ${exportedTags} ;;
    # host-report checks the number itself.
    diff\ *) exec ${hostReport} diff "''${command#diff }" ;;
  ''}
  ${lib.optionalString (tailscaleUnits != { }) ''
    tailscale-on) exec ${systemctl} start --no-block ${tailscaleUnits.up} ;;
    tailscale-off) exec ${systemctl} start --no-block ${tailscaleUnits.down} ;;
    tailscale-status) exec ${tailscale} status --json --peers=false ;;
  ''}
  ${lib.concatMapStrings (unit: ''
    ${lib.escapeShellArg "start ${unit}"}) exec ${systemctl} start --no-block ${unit} ;;
    ${lib.escapeShellArg "stop ${unit}"}) exec ${systemctl} stop --no-block ${unit} ;;
    ${lib.escapeShellArg "restart ${unit}"}) exec ${systemctl} restart --no-block ${unit} ;;
    # is-active exits non-zero for anything but active; the state is the answer.
    ${lib.escapeShellArg "status ${unit}"}) ${systemctl} is-active ${unit}; exit 0 ;;
  '') units}
  *)
    echo "remote-control: refused: ''${command:-<none>}" >&2
    exit 1
    ;;
  esac
''
