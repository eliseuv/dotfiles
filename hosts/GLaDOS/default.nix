# Main workstation
{ ... }:
{

  my.desktop = {
    hyprland.enable = true;
    gnome.enable = true;
    gdmMonitors = ./monitors.xml;
    bootvine.enable = true;
    waybar.disks = [
      {
        path = "/";
        icon = "󰆼";
      }
      {
        path = "/home";
        icon = "󰋜";
      }
      {
        path = "/run/media/evf/Storage";
        icon = "󰋊";
      }
      {
        path = "/run/media/evf/Research";
        icon = "󰉋";
      }
    ];
    monitors = [
      {
        output = "DP-1";
        mode = "1920x1080@60.0";
        position = "0x1080";
        transform = 1;
        bar = "minimal";
      }
      {
        output = "DP-3";
        mode = "2560x1080@74.99";
        position = "440x0";
        bar = "secondary";
      }
      {
        output = "HDMI-A-1";
        mode = "1920x1080@239.76";
        position = "1080x1080";
        bar = "main";
      }
    ];
  };

  my.hardware.nvidia.enable = true;

  my.services = {
    # Up at boot: wheatley proxies her terminal and Pluto over the tailnet.
    tailscale = {
      enable = true;
      upAtBoot = true;
    };
    nas.enable = true;
    containers.enable = true;
    virtualisation.enable = true;
    remotePowerOff.enable = true;
    dotfilesSwitch = {
      deployKey.enable = true;
      enable = true;
      allowPrimaryUserTest = true;
      allowPrimaryUserSwitch = true;
    };
    remoteTailscale.enable = true;
    # Served through wheatley's dashboard nginx, which proxies this subpath to
    # her (hosts/wheatley/system.nix).
    ttyd = {
      enable = true;
      basePath = "/glados/terminal";
    };
    # Likewise proxied by wheatley (hosts/wheatley/services/pluto.nix), which
    # starts and stops it from the dashboard over the remote-control login.
    pluto = {
      enable = true;
      basePath = "/glados/pluto/";
      bindAddress = "0.0.0.0";
    };
    remoteUnits = [ "pluto.service" ];
    beszelAgent.enable = true;
  };

  # Its firewall for the above and its dev servers (homelab/workstation.nix).
  my.homelab.workstation.enable = true;

  my.gaming = {
    enable = true;
    steam.enable = false;
  };

  my.secrets = {
    system.enable = true;
    user.enable = true;
  };

  my.home = {
    apps.enable = true;
    notes.enable = true;
    aven.enable = true;
    cloudSync.enable = true;
    remoteAccess.enable = true;
  };

}
