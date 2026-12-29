{ config, lib, ... }:
let
  id = "agent-skills-layout-migration";
  claudeSkillsDirectory = "${config.home.homeDirectory}/.claude/skills";
in
{

  # Both steps run before checkLinkTargets: the collision check would abort
  # the switch, unattended ones by dotfiles-switch included. Only evf's homes
  # ever had the old layout.
  config = lib.mkIf (config.home.username == "evf") {

    # programs.claude-code.skills made each skill a real directory of links,
    # and Home Manager refuses to replace a directory with a link. Only
    # directories holding nothing but Home Manager links are removed, so
    # hand-made content is left to fail loudly.
    home.activation.replaceManagedClaudeSkillDirectories = lib.hm.dag.entryBefore [ "checkLinkTargets" ] (
      lib.concatMapStrings (name: ''
        skillDirectory=${lib.escapeShellArg "${claudeSkillsDirectory}/${name}"}
        if [[ -d "$skillDirectory" && ! -L "$skillDirectory" ]] \
          && [[ -z "$(find "$skillDirectory" -mindepth 1 ! -type d ! -lname '/nix/store/*-home-manager-files/*' -print -quit)" ]]; then
          run rm -r $VERBOSE_ARG "$skillDirectory"
        fi
      '') (lib.attrNames config.my.home.agentSkills)
    );

    # Copies left by `aven skill install` block the Claude link and duplicate
    # the skill in Codex. Only a lone SKILL.md naming the aven skill is removed.
    home.activation.removeInstalledAvenSkill = lib.mkIf config.programs.aven.enable (
      lib.hm.dag.entryBefore [ "checkLinkTargets" ] ''
        for skillDirectory in "$HOME/.claude/skills/aven" "$HOME/.codex/skills/aven"; do
          if [[ -d "$skillDirectory" && ! -L "$skillDirectory" && -f "$skillDirectory/SKILL.md" && ! -L "$skillDirectory/SKILL.md" ]] \
            && [[ "$(ls -A "$skillDirectory")" == SKILL.md ]] \
            && grep -qx 'name: aven' "$skillDirectory/SKILL.md"; then
            run rm -r $VERBOSE_ARG "$skillDirectory"
          fi
        done
      ''
    );

    my.patches.${id} = {
      description = ''
        Clears the old skill layout before Home Manager links the new one:
        directories under ~/.claude/skills that programs.claude-code.skills
        filled with links, and the unmanaged copies of the aven skill that
        `aven skill install` wrote to ~/.claude/skills and ~/.codex/skills.
        Home Manager will not replace a real directory with a link, so the
        switch to ~/.agents/skills (Claude Code linked per skill, the aven
        skill built from the pinned binary) would otherwise abort.
      '';
      removeWhen = ''
        Every evf home (GLaDOS, chell, rattmann, tardis, wheatley) has
        switched to a generation with ~/.agents/skills: on each,
        ~/.claude/skills/<skill> is a link for every managed skill and
        ~/.codex/skills/aven does not exist.
      '';
      added = "2026-12-05";
      status = {
        checked = "2026-12-29";
        note = ''
          GLaDOS and wheatley are switched: every managed skill in
          ~/.claude/skills is a link and ~/.codex/skills/aven does not exist.
          chell and tardis were offline, and rattmann was not reachable, so
          none of the three is verified.
        '';
      };
    };

  };

}
