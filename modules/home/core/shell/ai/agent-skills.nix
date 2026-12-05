# User-level skills shared by every coding agent. ~/.agents/skills is the one
# source: Codex reads it natively, Claude Code only reads ~/.claude/skills, so
# each skill also gets a link there. Per-skill links rather than linking the
# whole directory, because Claude Code writes its own entries into
# ~/.claude/skills (claude.ai-synced skills, .trash) that must stay out of
# what other agents load.
{ config, lib, ... }:
let
  skills = config.my.home.agentSkills;
  sharedSkillsDirectory = "${config.home.homeDirectory}/.agents/skills";
in
{

  options.my.home.agentSkills = lib.mkOption {
    type = lib.types.attrsOf lib.types.path;
    default = { };
    description = ''
      Skill directories, each holding a SKILL.md, installed for every coding
      agent at ~/.agents/skills/<name>. Use this instead of
      programs.{claude-code,codex}.skills, which would duplicate them.
    '';
  };

  config.home.file = lib.mkMerge [
    (lib.mapAttrs' (
      name: source: lib.nameValuePair ".agents/skills/${name}" { inherit source; }
    ) skills)
    (lib.mapAttrs' (
      name: _:
      lib.nameValuePair ".claude/skills/${name}" {
        source = config.lib.file.mkOutOfStoreSymlink "${sharedSkillsDirectory}/${name}";
      }
    ) skills)
  ];

}
