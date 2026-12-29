{ lib, pkgs, ... }:
let
  # Escape hatch for a release newer than nixpkgs: run
  # `just pin-claude-code [version]` and point this at the manifest it writes,
  # e.g. ./claude-code-manifest.json. Set back to null (and delete the file)
  # once nixpkgs catches up, or this pin silently holds you back.
  manifestOverride = null;
in
{

  programs.claude-code = {
    enable = true;

    package =
      if manifestOverride == null then
        pkgs.claude-code
      else
        pkgs.claude-code.override { manifest = lib.importJSON manifestOverride; };
  };

  home.shellAliases.a = "claude";

}
