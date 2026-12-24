{
  config,
  lib,
  pkgs,
  ...
}:
let
  # uwsm waits up to 60s for graphical.target before it starts Hyprland, so any
  # slow boot unit leaves a blank screen after login. `-g 5` caps that; uwsm
  # then warns and sleeps 5s more. The session entry ships inside the package,
  # so it is replaced in a join, which spares rebuilding Hyprland. Overridable
  # because programs.hyprland passes enableXWayland to its package.
  hyprlandShortWait = lib.makeOverridable (
    {
      enableXWayland ? true,
    }:
    let
      hyprland = pkgs.hyprland.override { inherit enableXWayland; };
    in
    pkgs.symlinkJoin {
      inherit (hyprland) pname version;
      meta = removeAttrs hyprland.meta [ "outputsToInstall" ];
      paths = map (output: hyprland.${output}) hyprland.meta.outputsToInstall;
      postBuild = ''
        entry=share/wayland-sessions/hyprland-uwsm.desktop
        rm "$out/$entry"
        substitute ${hyprland}/$entry "$out/$entry" \
          --replace-fail "uwsm start " "uwsm start -g 5 "
      '';
      passthru = { inherit (hyprland) providedSessions; };
    }
  ) { };
in
{

  config = lib.mkIf config.my.desktop.hyprland.enable {

    programs.hyprland = {
      enable = true;
      package = hyprlandShortWait;
      withUWSM = true;
    };

  };

}
