# Read-only JSON of evf's aven tasks (active, inbox count, manual) for the
# phone's Home screen widget. The sync server can't serve it: it only holds
# end-to-end encrypted payloads. So this reads evf's own synced database.
#
# Loopback only; tailnet clients reach it over HTTPS through Tailscale serve,
# as Jellyfin does (media/jellyfin.nix): the widget fetches https only.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  backendPort = 3747;
  tailnetPort = 8743;
  aven = inputs.aven.packages.${pkgs.stdenv.hostPlatform.system}.default;
  tailscale = lib.getExe config.services.tailscale.package;
in
{

  systemd.services.aven-widget = {
    description = "Aven task summary for the Home screen widget";
    wantedBy = [ "multi-user.target" ];
    environment = {
      AVEN_BIN = lib.getExe' aven "aven";
      AVEN_WIDGET_PORT = toString backendPort;
    };
    serviceConfig = {
      ExecStart = "${lib.getExe pkgs.python3} ${./aven-widget.py}";
      # evf, so aven finds the database the user's aven-daemon keeps synced.
      User = "evf";
      Restart = "on-failure";
      RestartSec = 5;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = "read-only";
      # Reads still take aven's lock files and touch the WAL beside the db.
      ReadWritePaths = [ "/home/evf/.local/state/aven" ];
      PrivateTmp = true;
      PrivateDevices = true;
    };
  };

  systemd.services.aven-widget-tailscale-serve = {
    description = "Serve the aven widget summary over HTTPS on the tailnet";
    after = [
      "tailscaled.service"
      "aven-widget.service"
    ];
    wants = [ "tailscaled.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStartPre = "${tailscale} wait --timeout=60s";
      ExecStart = "${tailscale} serve --bg --https=${toString tailnetPort} http://127.0.0.1:${toString backendPort}";
      ExecStop = "${tailscale} serve --https=${toString tailnetPort} off";
    };
  };

}
