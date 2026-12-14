# Remote access to the NAS's personal-files share (nas.nix) for use over the
# tailnet like a cloud drive: SFTPGo's web client (upload, download, share
# links) plus SFTP for phone and desktop clients. SFTPGo serves the files as
# they are, so they stay ordinary files on the share; there is no sync client.
# Its own state (users, host keys) lives in /var/lib/sftpgo, off the share.
{ config, lib, ... }:
let
  driveRoot = "/mnt/drive";
  webPort = 8081; # qBittorrent has 8080.
  sftpPort = 2022;
in
{

  services.sftpgo = {
    enable = true;
    group = "drive";
    extraReadWriteDirs = [ driveRoot ];
    settings = {
      httpd.bindings = [
        {
          address = "0.0.0.0";
          port = webPort;
          enable_web_admin = true;
          enable_web_client = true;
        }
      ];
      sftpd.bindings = [
        {
          address = "0.0.0.0";
          port = sftpPort;
        }
      ];
      # Only acts on an empty database: later admin password changes happen in
      # the UI. The drive user (home ${driveRoot}) is created there too.
      data_provider.create_default_admin = true;
    };
  };

  # Pinned like `media`: NFS passes numeric IDs through, so files written here
  # keep meaning the same group on the NAS. A share-specific group keeps this
  # service away from the media library.
  users.groups.drive.gid = 983;
  users.users.${config.my.host.primaryUser}.extraGroups = [ "drive" ];

  systemd.services.sftpgo = {
    serviceConfig = {
      # Group-writable so the primary user (and DSM, via the group) can work on
      # what SFTPGo creates; the module's default is 0077.
      UMask = lib.mkForce "0002";
      EnvironmentFile = config.sops.templates."sftpgo.env".path;
    };
    # Hard dependency: never serve (or write into) the bare mountpoint if the
    # NAS is down.
    unitConfig.RequiresMountsFor = driveRoot;
    requires = [ "drive-dirs.service" ];
    after = [ "drive-dirs.service" ];
  };

  sops.secrets."sftpgo/admin-password" = { };
  sops.templates."sftpgo.env" = {
    content = ''
      SFTPGO_DEFAULT_ADMIN_USERNAME=admin
      SFTPGO_DEFAULT_ADMIN_PASSWORD=${config.sops.placeholder."sftpgo/admin-password"}
    '';
    restartUnits = [ "sftpgo.service" ];
  };

  # Not tmpfiles, for the reason given for media-dirs (../nas.nix, media/default.nix):
  # an entry for the root would stall boot on the automount.
  systemd.services.drive-dirs = {
    description = "Create the drive directory on the NAS share";
    unitConfig.RequiresMountsFor = driveRoot;
    serviceConfig.Type = "oneshot";
    serviceConfig.RemainAfterExit = true;
    script = ''
      install -d -m 2775 -o root -g drive ${driveRoot}
    '';
  };

  homelab.services.drive = {
    port = webPort;
    expose = "tailnet";
    dashboard = {
      name = "Drive";
      group = "Tools";
      description = "Files on Companion Cube";
      icon = "sh-sftpgo.svg";
      unit = "sftpgo.service";
    };
  };
  homelab.services.drive-sftp = {
    port = sftpPort;
    expose = "tailnet";
  };

}
