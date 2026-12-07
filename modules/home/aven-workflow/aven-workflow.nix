# The agent-facing layer on top of aven: the workflow skills, the checker that
# enforces the conventions (the work-tracking part of
# core/shell/ai/working-agreement.md) and the extractor that carries out
# epic plans. Follows programs.aven.enable so it only exists where aven does.
{ config, lib, pkgs, ... }:
let
  avenLint = pkgs.writers.writePython3Bin "aven-lint" {
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ./aven-lint.py);

  # Reuses the linter's parser and checks by loading it from the store.
  avenExtract = pkgs.writers.writePython3Bin "aven-extract" {
    flakeIgnore = [ "E501" ];
  } (builtins.replaceStrings [ "@avenLint@" ] [ "${./aven-lint.py}" ] (builtins.readFile ./aven-extract.py));

  skillsDirectory = ./skills;
  workflowSkills = lib.mapAttrs (name: _: skillsDirectory + "/${name}") (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir skillsDirectory)
  );
in
{

  config = lib.mkIf config.programs.aven.enable {

    home.packages = [ avenLint avenExtract ];

    # Imported by learning repos' CLAUDE.md; scaffolded there by the scope skill.
    home.file.".claude/includes/assisted-learning.md".source = ./assisted-learning.md;

    my.home.agentSkills = workflowSkills;

    programs = {
      codex.settings.sandbox_workspace_write.writable_roots = [
        "${config.home.homeDirectory}/Projects"
        "${config.home.homeDirectory}/dotfiles"
        "${config.xdg.stateHome}/aven"
        "${config.xdg.configHome}/aven"
        "${config.home.homeDirectory}/Documents/notes/Idea"
      ];

      # Global exec policy: matching commands run without a prompt and outside
      # the sandbox, which would otherwise block aven's database under
      # ~/.local/state/aven. Deleting stays manual; the strictest decision wins.
      codex.rules.aven = ''
        prefix_rule(
          pattern = ["aven"],
          decision = "allow",
          justification = "Local aven task manager, driven by the workflow skills.",
          match = ["aven list", "aven note T-1 text"],
        )
        prefix_rule(
          pattern = ["aven-lint"],
          decision = "allow",
          justification = "Read-only structure checker for aven projects.",
          match = ["aven-lint --project demo"],
        )
        prefix_rule(
          pattern = ["aven-extract"],
          decision = "allow",
          justification = "Moves ready plan items of a started aven epic into tasks.",
          match = ["aven-extract --epic T-1"],
        )
        prefix_rule(
          pattern = ["aven", "delete"],
          decision = "forbidden",
          justification = "Task deletion is a manual act.",
          match = ["aven delete T-1"],
          not_match = ["aven list"],
        )
      '';
    };

  };

}
