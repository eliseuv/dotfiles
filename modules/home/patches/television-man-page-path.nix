{
  config,
  lib,
  pkgs,
  ...
}:
let
  id = "television-man-page-path";
in
{

  config = lib.mkIf config.programs.television.enable {

    programs.television.package = pkgs.television.overrideAttrs (previous: {
      postInstall =
        builtins.replaceStrings
          [ "installManPage target/${pkgs.stdenv.hostPlatform.rust.cargoShortTarget}/assets/tv.1" ]
          [ ''installManPage "$(find target -path '*/assets/tv.1' -print -quit)"'' ]
          previous.postInstall;
    });

    my.patches.${id} = {
      description = ''
        Finds television's man page wherever the build left it. Its build.rs
        writes it a fixed number of directories above OUT_DIR, which is one
        level deeper with cargo 1.100, so the fixed path in nixpkgs'
        postInstall does not exist and the package fails to install.
      '';
      removeWhen = ''
        `nix build nixpkgs#television` succeeds with the locked nixpkgs.
      '';
      added = "2026-12-25";
      status = {
        checked = "2026-12-25";
        note = ''
          Locked nixpkgs has television 0.15.9 and cargo 1.100.1; its build
          stops in installPhase at a missing assets/tv.1. nixpkgs master has
          the same path.
        '';
      };
      staleWhen = lib.versionOlder "0.15.9" pkgs.television.version;
    };

  };

}
