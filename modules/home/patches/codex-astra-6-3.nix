{
  config,
  lib,
  pkgs-master,
  ...
}:
{
  # Not on chell: the pinned version isn't in the binary cache, and building
  # it from source there coincided with hard freezes (chell-freeze-memtest).
  # chell keeps nixpkgs-master's cached Codex CLI.
  config =
    lib.mkIf
      (
        config.programs.codex.enable
        && config.my.host.name != "chell"
        && lib.versionOlder pkgs-master.codex.version "0.177.1"
      )
      {
        programs.codex.package = lib.mkForce (
          pkgs-master.codex.overrideAttrs (
            finalAttrs: prevAttrs: {
              version = "0.177.3";
              # Keep the source revision and client/helper build stamps on the same commit.
              buildCommit = "58a34cdec07973026e933ce8ee6d436df11d22b9";
              cargoHash = "sha256-VhI0Y14sF+WoMW8TF6tJe1/Km1qcJ0P582tU1Z3zsqs=";
              src = prevAttrs.src.override {
                rev = finalAttrs.buildCommit;
                hash = "sha256-+F6+o65JDjYEDPFZ0GNbDdnQuarpK1mVULhpjVS+3P0=";
              };
            }
          )
        );

        my.patches.codex-astra-6-3 = {
          description = ''
            Pins Codex CLI to 0.177.3 while nixpkgs-master supplies a version
            older than 0.177.1, the minimum for GPT-6.3 Astra with ChatGPT sign-in.
            Not applied on chell, which builds nothing this large from source
            while its freezes are investigated, so chell has no Astra.
          '';
          upstream = [ ];
          removeWhen = ''
            The locked nixpkgs-master provides Codex CLI 0.177.1 or later.
            The override stops applying automatically at that version.
          '';
          added = "2026-12-12";
          status = {
            checked = "2026-12-12";
            note = "The locked nixpkgs-master provides Codex CLI 0.175.0.";
          };
        };
      };
}
