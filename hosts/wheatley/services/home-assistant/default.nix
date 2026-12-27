# Home Assistant: plain HTTP on the LAN and tailnet, HTTPS over the tailnet
# via Tailscale serve, which the Companion app uses. Never public: the port is
# opened only by the registry (homelab/firewall.nix). Accounts are its own;
# the first visit creates the owner, so do that right after the first start.
#
# Devices, automations and users are managed in its UI and live in
# /var/lib/hass. Here is only the base config and which integrations have
# their dependencies packaged (`extraComponents`): one missing from it can be
# discovered but fails to set up.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  port = 8123;
  tailnetPort = 8443; # 443 is taken.

  # Settings > System > Network, reasserted on every start.
  httpSettings = {
    server_port = port;
    # Tailscale serve, below.
    use_x_forwarded_for = true;
    trusted_proxies = [
      "127.0.0.1/32"
      "::1/128"
    ];
    # The dashboard's /home/ page frames it from another origin.
    use_x_frame_options = false;
  };
  # Its first storage format, which it upgrades and fills with defaults.
  httpSeed = pkgs.writeText "home-assistant-http.json" (
    builtins.toJSON {
      version = 1;
      minor_version = 1;
      key = "http";
      data = httpSettings;
    }
  );

  dashboard = ../../../../modules/nixos/homelab/dashboard;
  svg = import (dashboard + "/_svg.nix");
  page = pkgs.linkFarm "home-page" {
    "index.html" = pkgs.writeText "index.html" (
      builtins.replaceStrings
        [ "@favicon@" "@iris@" "@port@" ]
        [
          (svg.iris "#ff9a00")
          (svg.iris "black")
          (toString port)
        ]
        (builtins.readFile ./page.html)
    );
    "host.css" = dashboard + "/host-page/host.css";
  };
in
{

  imports = [ ./backup.nix ];

  services.home-assistant = {
    enable = true;
    extraComponents = [
      "default_config"
      "met"
      "mobile_app"
      "wake_on_lan"
    ];
    config = {
      default_config = { };
      # Any core setting in YAML makes Home Assistant take all of them from
      # there, and the module sets this one by default. Null leaves name,
      # location, units and time zone to onboarding; this repo is public.
      homeassistant.time_zone = null;
    };
  };

  # Not `config.http`: since 2026.8 that YAML is imported once, as a trial
  # that reverts itself after five minutes unless an admin confirms it in the
  # UI, and 2027.2 drops it. So the settings go where it keeps confirmed ones.
  systemd.services.home-assistant.preStart = lib.mkAfter ''
    http=${config.services.home-assistant.configDir}/.storage/http
    if [ -e "$http" ]; then
      ${lib.getExe pkgs.jq} --argjson settings ${lib.escapeShellArg (builtins.toJSON httpSettings)} \
        'if .data.stable then .data.stable += $settings else . end' "$http" > "$http.new"
      mv "$http.new" "$http"
    else
      install -D -m 0600 ${httpSeed} "$http"
    fi
  '';

  homelab.services.home-assistant = {
    inherit port;
    expose = "tailnet";
    dashboard = {
      name = "Home Assistant";
      group = "Tools";
      order = 2;
      description = "Home automation";
      icon = "home-assistant.svg";
      unit = "home-assistant.service";
    };
  };

  # The dashboard's page around it, linked from its shortcuts
  # (dashboard/tasks.js).
  services.nginx.virtualHosts.dashboard.locations."/home/".alias = "${page}/";

  # HTTPS with a real certificate, as for Jellyfin (media/jellyfin.nix, which
  # says why node serve).
  systemd.services.home-assistant-tailscale-serve =
    let
      tailscale = lib.getExe config.services.tailscale.package;
    in
    {
      description = "Serve Home Assistant over HTTPS on the tailnet";
      after = [
        "tailscaled.service"
        "home-assistant.service"
      ];
      wants = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # tailscaled can be active while its backend is still in NoState.
        ExecStartPre = "${tailscale} wait --timeout=60s";
        ExecStart = "${tailscale} serve --bg --https=${toString tailnetPort} http://127.0.0.1:${toString port}";
        ExecStop = "${tailscale} serve --https=${toString tailnetPort} off";
      };
    };

}
