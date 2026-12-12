{
  pkgs,
  pkgs-master,
  ...
}:
let
  # Drop the override once nixpkgs-master carries this release or newer.
  # Keep the source revision and client/helper build stamps on the same commit.
  # Releases that bump the rusty_v8 crate also need the librusty_v8 arg
  # overridden; see pkgs/by-name/co/codex/librusty_v8.nix in nixpkgs.
  versionOverride = {
    version = "0.177.3";
    buildCommit = "58a34cdec07973026e933ce8ee6d436df11d22b9";
    srcHash = "sha256-+F6+o65JDjYEDPFZ0GNbDdnQuarpK1mVULhpjVS+3P0=";
    cargoHash = "sha256-VhI0Y14sF+WoMW8TF6tJe1/Km1qcJ0P582tU1Z3zsqs=";
  };
in
{

  home.packages = [ pkgs.bubblewrap ];

  programs.codex = {
    enable = true;

    # nixos-unstable lags upstream releases for this package; track
    # nixpkgs master instead
    package =
      if versionOverride == null then
        pkgs-master.codex
      else
        pkgs-master.codex.overrideAttrs (
          finalAttrs: prevAttrs: {
            inherit (versionOverride) version buildCommit cargoHash;
            src = prevAttrs.src.override {
              rev = finalAttrs.buildCommit;
              hash = versionOverride.srcHash;
            };
          }
        );
  };

}
