# One HTTPS origin on the tailnet for the phone's Home screen widgets, with a
# route per backend: `homelab.widgetApi.routes.tasks.port = 3747` serves that
# backend at https://<host>.<tailnet>/tasks/..., with the prefix stripped, so
# a backend answers /active, not /tasks/active, and knows nothing of where it
# is mounted.
#
# Tailscale serve gives the certificate and keeps it to the tailnet; nginx
# behind it does the routing, so adding a route touches no serve config.
# Phone widgets fetch only on 443, hence the default. Node serve rather than
# services.tailscale.serve, as for Jellyfin (hosts/wheatley/services/media).
{ config, lib, ... }:
let
  cfg = config.homelab.widgetApi;
  tailscale = lib.getExe config.services.tailscale.package;
in
{

  options.homelab.widgetApi = {
    tailnetPort = lib.mkOption {
      type = lib.types.port;
      default = 443;
      description = "Tailnet HTTPS port the widgets fetch from.";
    };
    gatewayPort = lib.mkOption {
      type = lib.types.port;
      default = 3740;
      description = "Loopback port of the nginx gateway that Tailscale serve proxies to.";
    };
    routes = lib.mkOption {
      default = { };
      description = "Backends keyed by their path prefix, each listening on loopback.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.port = lib.mkOption {
            type = lib.types.port;
            description = "Loopback port of the backend.";
          };
        }
      );
    };
  };

  config = lib.mkIf (cfg.routes != { }) {

    services.nginx = {
      enable = true;
      virtualHosts.widget-api = {
        listen = [
          {
            addr = "127.0.0.1";
            port = cfg.gatewayPort;
          }
        ];
        locations = {
          "/".extraConfig = ''
            default_type application/json;
            return 404 '{"error": "no such route"}';
          '';
        }
        // lib.mapAttrs' (
          name: route:
          lib.nameValuePair "/${name}/" {
            # The trailing slash makes nginx strip the prefix.
            proxyPass = "http://127.0.0.1:${toString route.port}/";
          }
        ) cfg.routes;
      };
    };

    systemd.services.widget-api-tailscale-serve = {
      description = "Serve the widget API over HTTPS on the tailnet";
      after = [
        "tailscaled.service"
        "nginx.service"
      ];
      wants = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # tailscaled can be active while its backend is still in NoState.
        ExecStartPre = "${tailscale} wait --timeout=60s";
        ExecStart = "${tailscale} serve --bg --https=${toString cfg.tailnetPort} http://127.0.0.1:${toString cfg.gatewayPort}";
        ExecStop = "${tailscale} serve --https=${toString cfg.tailnetPort} off";
      };
    };

  };

}
