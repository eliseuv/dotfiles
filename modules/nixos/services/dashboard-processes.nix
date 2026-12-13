{
  config,
  lib,
  pkgs,
  ...
}:
let
  local = config.my.homelab.enable;
  helper = ../homelab/dashboard/processes.py;
in
{
  config = lib.mkIf config.my.services.dotfilesSwitch.enable {
    # Only the host's dashboard agent can submit actions. Snapshot collection
    # runs unprivileged, outside this service.
    systemd.sockets.dashboard-signal = {
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = "/run/dashboard-signal.sock";
        SocketUser = if local then "svcctl" else "remote-control";
        SocketMode = "0600";
        Accept = true;
        MaxConnections = 4;
      };
    };
    systemd.services."dashboard-signal@" = {
      description = "Validate and send one dashboard process signal";
      serviceConfig = {
        ExecStart = "${lib.getExe pkgs.python3} -IS ${helper} serve";
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
        RuntimeMaxSec = 8;
        DynamicUser = true;
        User = "dashboard-signal";
        CapabilityBoundingSet = [ "CAP_KILL" ];
        AmbientCapabilities = [ "CAP_KILL" ];
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateDevices = true;
        PrivateNetwork = true;
        PrivateTmp = true;
        RestrictAddressFamilies = [ "AF_UNIX" ];
        RestrictSUIDSGID = true;
        LockPersonality = true;
      };
    };
  };
}
