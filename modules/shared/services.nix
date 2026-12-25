{ lib, ... }:
{

  options.my = {

    services = {

      tailscale = {
        enable = lib.mkEnableOption "Tailscale";
        upAtBoot = lib.mkEnableOption "bringing Tailscale up at every boot, undoing a `tailscale down` from the last session" // {
          default = true;
        };
      };
      containers.enable = lib.mkEnableOption "Docker (rootless) and Podman";
      virtualisation.enable = lib.mkEnableOption "libvirt/QEMU virtual machines";
      remotePowerOff.enable = lib.mkEnableOption "power-off and reboot over SSH from the homelab dashboard";
      dotfilesSwitch = {
        enable = lib.mkEnableOption "dotfiles-switch.service, which pulls origin/master and switches to it, and the generation reports of the homelab dashboard's host pages";
        allowPrimaryUserTest = lib.mkEnableOption "passwordless activation of the local system test unit by the primary user (effectively root access through the editable checkout)";
        allowPrimaryUserSwitch = lib.mkEnableOption "passwordless start of the full switch unit by the primary user; no more access than allowPrimaryUserTest, since it builds the same checkout";
        deployKey.enable = lib.mkEnableOption "pushing with this host's own GitHub deploy key (sops secret dotfiles/deploy-key in secrets/hosts/<host>.yaml); enable it once the key is provisioned (README)";
        revisionsDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/dotfiles-revisions";
          readOnly = true;
          description = "Where the commit each system was built from is recorded, one file per system store hash (services/dotfiles-switch.nix); the Justfile's record-gen hardcodes it.";
        };
        tagsDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/dotfiles-switch/tags";
          readOnly = true;
          description = "Where dotfiles-switch exports each generation tag it creates, as the raw tag object in a file named after the tag, for the dashboard host to publish (services/dotfiles-switch.nix).";
        };
      };
      remoteTailscale.enable = lib.mkEnableOption "turning Tailscale on and off over SSH from the homelab dashboard (needs my.services.tailscale)";
      remoteUnits = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "systemd units the homelab dashboard may start, stop, restart and query over SSH (services/remote-control.nix).";
      };

      gitHub = {
        enable = lib.mkEnableOption "the central git hub: bare repos under `root`, created on first push over SSH, with an optional per-repo push to GitHub (services/git-hub.nix)";
        root = lib.mkOption {
          type = lib.types.str;
          default = "/srv/git";
          description = "Directory holding the bare repositories; also the git user's home.";
        };
        authorizedKeys = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Public keys of the hosts that push here. Each is pinned to the hub's forced command, so none gets a shell.";
        };
      };

      ttyd = {
        enable = lib.mkEnableOption "the ttyd web terminal (the primary user's `mux-attach` session); it has no login of its own, so it belongs behind the homelab dashboard's nginx";
        port = lib.mkOption {
          type = lib.types.port;
          default = 3000;
        };
        basePath = lib.mkOption {
          type = lib.types.str;
          default = "/";
          description = "URL path ttyd serves under, for when it sits behind a reverse proxy at a subpath.";
        };
        interface = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Network interface ttyd binds to (`lo` when its proxy is on the same host); null for all.";
        };
      };

      pluto = {
        enable = lib.mkEnableOption "the Pluto notebook server (as the primary user), started on demand; its secret is the `pluto/secret` sops secret";
        port = lib.mkOption {
          type = lib.types.port;
          default = 1234;
        };
        basePath = lib.mkOption {
          type = lib.types.str;
          default = "/";
          description = "URL path Pluto serves under (its `base_url`), for when it sits behind a reverse proxy at a subpath; starts and ends with `/`.";
        };
        bindAddress = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Address Pluto listens on; anything but loopback needs a firewall rule admitting only its proxy.";
        };
      };

      # CompanionCube, the Synology NAS
      nas = {
        enable = lib.mkEnableOption "the NAS's personal share over NFS, mounted on demand with `nas mount`";
        address = lib.mkOption {
          type = lib.types.str;
          default = "companioncube.local";
          description = "The NAS's LAN name, resolved over mDNS (the router hands out no fixed addresses).";
        };
        tailnetAddress = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            The NAS's tailnet address. When set, `nas mount tailnet` mounts the
            share over the tailnet, for use away from the LAN.
          '';
        };
      };

      beszelAgent.enable = lib.mkEnableOption "the Beszel agent, polled by wheatley's hub (services/beszel-agent.nix)";

    };

    gaming = {
      enable = lib.mkEnableOption "games (Steam on NixOS)";
      steam.enable = lib.mkEnableOption "Steam, on NixOS hosts with gaming" // {
        default = true;
      };
    };

    homelab = {
      enable = lib.mkEnableOption "the homelab service registry, its firewall policy and dashboard";
      dashboardSshAuthorizedKeys = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Public SSH keys allowed to submit dashboard menu actions on this host.";
      };
      workstation.enable = lib.mkEnableOption "the firewall of a desktop whose servers the homelab dashboard fronts: its dev ports open to the LAN and tailnet, its ttyd and Pluto to the dashboard host only, all from homelab.network.ports (homelab/workstation.nix)";
    };

    secrets = {
      system.enable = lib.mkEnableOption "sops-nix host secrets, from secrets/hosts/<host>.yaml";
      user.enable = lib.mkEnableOption "sops-nix user secrets (secrets/users/<user>.yaml) and the password store";
    };

  };

}
