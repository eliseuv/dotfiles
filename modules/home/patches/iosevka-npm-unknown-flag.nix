{
  config,
  lib,
  pkgs,
  ...
}:
let
  id = "iosevka-npm-unknown-flag";
in
{

  config = lib.mkIf (config.my.desktop.hyprland.enable || config.my.desktop.i3.enable) {

    # The prebuilt release of the same family. Fixing the npm call instead
    # would compile every style locally, as no cache has that build.
    home.packages = [ pkgs.iosevka-bin ];

    my.patches.${id} = {
      description = ''
        Installs iosevka-bin in place of iosevka, which fails to build:
        nixpkgs passes `--targets` to `npm run build` before the `--`, and the
        npm of nodejs_latest (27) rejects flags it does not know.
      '';
      upstream = [
        "https://github.com/NixOS/nixpkgs/issues/607212"
        "https://github.com/NixOS/nixpkgs/pull/607305"
      ];
      removeWhen = ''
        NixOS/nixpkgs#607305 (or another fix of iosevka's buildPhase) is in the
        locked nixpkgs and `nix build nixpkgs#iosevka` succeeds.
      '';
      added = "2026-12-25";
      status = {
        checked = "2026-12-25";
        note = ''
          Locked nixpkgs has iosevka 34.9.2; its build stops in buildPhase with
          "Unknown cli flag: --targets". The issue and the PR are open.
          iosevka-bin is 34.9.0.
        '';
      };
      staleWhen = !lib.hasInfix "--targets" pkgs.iosevka.buildPhase;
      locations = [ "modules/home/desktop/rofi/default.nix" ];
    };

  };

}
