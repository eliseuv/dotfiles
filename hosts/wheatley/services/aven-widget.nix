# Read-only JSON of evf's aven tasks for the phone's Home screen widgets,
# mounted at /tasks/ of the widget API (homelab/widget-api.nix). The sync
# server can't serve it: it only holds end-to-end encrypted payloads. So this
# reads evf's own synced database.
{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  backendPort = 3747;
  aven = inputs.aven.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{

  systemd.services.aven-widget = {
    description = "Aven task summaries for the Home screen widgets";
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

  homelab.widgetApi.routes.tasks.port = backendPort;

}
