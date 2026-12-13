{
  config,
  lib,
  pkgs,
  ...
}:
let
  user = config.users.users.${config.my.host.primaryUser};
  uid = toString user.uid;
in
{
  config = lib.mkIf config.my.services.dotfilesSwitch.enable {
    systemd.sockets.dashboard-sessions = {
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = "/run/dashboard-sessions.sock";
        SocketUser = if config.my.homelab.enable then "svcctl" else "remote-control";
        SocketMode = "0600";
        Accept = true;
        MaxConnections = 4;
      };
    };

    systemd.services."dashboard-sessions@" = {
      description = "List agent sessions or issue a one-use web terminal ticket";
      requires = [ "user@${uid}.service" ];
      after = [ "user@${uid}.service" ];
      environment = {
        XDG_RUNTIME_DIR = "/run/user/${uid}";
        DBUS_SESSION_BUS_ADDRESS = "unix:path=/run/user/${uid}/bus";
      };
      serviceConfig = {
        User = user.name;
        WorkingDirectory = user.home;
        ExecStart = "${lib.getExe pkgs.python3} -I ${../homelab/dashboard/agent_sessions.py} serve";
        Environment = "PATH=${user.home}/.nix-profile/bin:/etc/profiles/per-user/${user.name}/bin:/run/current-system/sw/bin";
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
        RuntimeMaxSec = 17;
        UMask = "0077";
        NoNewPrivileges = true;
      };
    };
  };
}
