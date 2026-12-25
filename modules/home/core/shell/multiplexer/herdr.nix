# Agent multiplexer, installed for evf only: modules/home applies to every
# user of a host, and dani does not use it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Generated from the binary so the skill and the integration hooks always
  # match the installed CLI (its own description says the binary is the
  # authority on syntax). The installer refuses to run without the agent's
  # config directory, hence the mkdir. The hooks shell out to python3 and
  # silently no-op without it, so PATH is pinned rather than inherited.
  generated =
    pkgs.runCommand "herdr-generated"
      {
        nativeBuildInputs = [ pkgs.herdr ];
      }
      ''
        export HOME=$TMPDIR/home
        mkdir -p $HOME/.claude $HOME/.codex $out/skill

        herdr --skill > $out/skill/SKILL.md
        herdr integration install claude
        herdr integration install codex

        for hook in $HOME/.claude/hooks/herdr-agent-state.sh $HOME/.codex/herdr-agent-state.sh; do
          sed -i '/^set -eu$/a export PATH=${pkgs.python3}/bin:"$PATH"' "$hook"
        done
        cp $HOME/.claude/hooks/herdr-agent-state.sh $out/claude.sh
        cp $HOME/.codex/herdr-agent-state.sh $out/codex.sh
      '';

  palette = (lib.importJSON ./_catppuccin-palette.json).${config.my.theme.flavor};

  # Ctrl-h/j/k/l like vim-tmux-navigator: Neovim gets the key when it is the
  # focused program (and moves on to the next pane from its outermost split,
  # see term.lua in its config), otherwise the focus moves. Same program
  # pattern as the tmux plugin. Herdr passes the active pane and its own binary
  # in the environment.
  navigate = pkgs.writeShellScript "herdr-navigate" ''
    direction=$1 key=$2
    if "$HERDR_BIN_PATH" pane process-info --pane "$HERDR_ACTIVE_PANE_ID" \
      | ${lib.getExe pkgs.jq} -e '
          any(.result.process_info.foreground_processes[];
            .argv[0] // "" | split("/") | last // ""
            | test("^\\.?g?(view|l?n?vim?x?|fzf)(diff)?(-wrapped)?$"; "i"))
        ' > /dev/null; then
      exec "$HERDR_BIN_PATH" pane send-keys "$HERDR_ACTIVE_PANE_ID" "$key"
    fi
    exec "$HERDR_BIN_PATH" pane focus --pane "$HERDR_ACTIVE_PANE_ID" --direction "$direction"
  '';
  navigateBind = key: direction: {
    inherit key;
    type = "shell";
    command = "${navigate} ${direction} ${key}";
  };

  # The server links the SSH_AUTH_SOCK it starts with into every pane and
  # never refreshes it on reattach, so a forwarded agent goes stale once the
  # SSH login that spawned the server closes. Pinning the local gpg-agent
  # socket trades agent forwarding inside panes for a socket that outlives
  # any connection.
  herdrWithGpgAgent = pkgs.symlinkJoin {
    name = "herdr-gpg-agent-${pkgs.herdr.version}";
    paths = [ pkgs.herdr ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/herdr \
        --run 'export SSH_AUTH_SOCK="$(${config.programs.gpg.package}/bin/gpgconf --list-dirs agent-ssh-socket)"'
    '';
    inherit (pkgs.herdr) meta;
  };

  hookCommand = script: "bash '${script}' session";
  claudeHookScript = "${config.home.homeDirectory}/.claude/hooks/herdr-agent-state.sh";
  codexHookScript = "${config.home.homeDirectory}/.codex/herdr-agent-state.sh";
in
{

  config = lib.mkIf (config.home.username == "evf") {
    programs.herdr = {
      enable = true;
      package = herdrWithGpgAgent;
      # Herdr's settings screen writes config.toml itself.
      mutableSettings = true;
      # Herdr only ships mocha ("catppuccin") and latte; frappe and macchiato
      # fall back to mocha.
      settings.ui = {
        # Mirrors zellij's status bar: on top, hostname and clock at the right.
        tab_bar_position = "top";
        tab_bar_right = [
          { type = "hostname"; }
          {
            type = "datetime";
            format = "%Y-%m-%d %H:%M";
          }
        ];
        # Herdr takes a hex accent, not a Catppuccin name.
        accent = palette.${config.my.theme.accent};
        # Dividers between panes only, and unnamed new tabs, like tmux
        pane_outer_borders = false;
        pane_gaps = false;
        prompt_new_tab_name = false;
      };
      # The keys tmux.nix and zellij.nix use, where herdr has the action
      settings.keys = {
        prefix = "alt+space";
        split_vertical = "prefix+l";
        split_horizontal = "prefix+j";
        # Herdr has no last-tab action
        last_pane = [
          "prefix+h"
          "prefix+semicolon"
        ];
        detach = "prefix+d";
        rename_tab = "prefix+comma";
        previous_tab = [
          "prefix+p"
          "ctrl+shift+h"
        ];
        next_tab = [
          "prefix+n"
          "ctrl+shift+l"
        ];
        edit_scrollback = [
          "prefix+e"
          "prefix+["
        ];
        # Taken by the splits, last pane and popup above; Ctrl moves instead
        focus_pane_left = "";
        focus_pane_down = "";
        focus_pane_up = "";
        focus_pane_right = "";
        command = [
          (navigateBind "ctrl+h" "left")
          (navigateBind "ctrl+j" "down")
          (navigateBind "ctrl+k" "up")
          (navigateBind "ctrl+l" "right")
          # A new shell each time: herdr popups do not persist
          {
            key = "prefix+k";
            type = "popup";
            command = ''exec "$SHELL"'';
            width = "90%";
            height = "90%";
          }
        ];
      };
      settings.theme.name =
        if config.my.theme.flavor == "latte" then "catppuccin-latte" else "catppuccin";
    };
    home.shellAliases = {
      h = "herdr";
      ha = "herdr session attach";
      hn = "herdr --session";
      hl = "herdr session list";
    };

    my.home.agentSkills.herdr = "${generated}/skill";

    programs.claude-code = {
      hooks."herdr-agent-state.sh" = "${generated}/claude.sh";
      # Claude Code rewrites settings.json itself (/config, theme), so merge
      # the declared keys into a writable file instead of owning it outright.
      mutableSettings = true;
      settings.hooks.SessionStart = [
        {
          matcher = "^(startup|resume|clear|compact|fork)$";
          hooks = [
            {
              type = "command";
              command = hookCommand claudeHookScript;
              timeout = 10;
            }
          ];
        }
      ];
    };

    programs.codex = {
      mutableSettings = true;
      settings.features.hooks = true;
      hooks.SessionStart = [
        {
          hooks = [
            {
              type = "command";
              command = hookCommand codexHookScript;
              timeout = 10;
            }
          ];
        }
      ];
    };

    home.file.".codex/herdr-agent-state.sh" = {
      source = "${generated}/codex.sh";
      executable = true;
    };
  };

}
