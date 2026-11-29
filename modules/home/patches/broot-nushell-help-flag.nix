{ lib, pkgs, ... }:
let
  id = "broot-nushell-help-flag";
in
{

  config = {

    # The launcher is generated from the broot package, so it can't be
    # corrected short of rebuilding broot; zsh keeps its `br`.
    programs.broot.enableNushellIntegration = false;

    my.patches.${id} = {
      description = ''
        Disables broot's Nushell integration, so Nushell has no `br`. The
        launcher of broot older than 1.62.0 declares a `--help` flag, which
        Nushell 0.117 rejects as reserved; the parse error stops config.nu
        from loading.
      '';
      upstream = [ "https://github.com/Canop/broot/issues/1230" ];
      removeWhen = ''
        pkgs.broot in the locked nixpkgs is 1.62.0 or later. After removing,
        a new Nushell session loads without errors and has `br`.
      '';
      added = "2026-11-29";
      status = {
        checked = "2026-11-29";
        note = ''
          Seen on GLaDOS with Nushell 0.117.0 and broot 1.61.0. nixpkgs
          master also has broot 1.61.0.
        '';
      };
      staleWhen = lib.versionAtLeast pkgs.broot.version "1.62.0";
    };

  };

}
