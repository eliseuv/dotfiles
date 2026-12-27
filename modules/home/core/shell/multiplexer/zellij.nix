# Modeled after tmux.nix; kept in sync with
# ~/Projects/windows-dotfiles/zellij/config.kdl (the Windows port of this
# same tmux reference).
#
# Settings from that reference with no Zellij equivalent (checked, not
# missed):
#   - escapeTime / focusEvents / clock24: no matching settings.* option
#     exists. repeat-time's equivalent is the persistent Resize mode instead
#     (see the tmux-mode "r" binding below) rather than a timed repeat window.
#   - terminal-overrides ",*:RGB" (Neovim color fix): no equivalent knob;
#     Zellij's own terminal handling doesn't need one.
#   - tmux-fingers (URL/hash/path picker): no bundled Zellij plugin
#     equivalent.
#   - tmux-floax's cross-tab scratchpad: each tab has its own floating pane
#     instead (bound to "k" below, at floax's 90% size).
#   - tmuxinator-cwd / smug (session-template launchers): no Zellij
#     equivalent. Zellij's own bundled session-manager plugin (reachable via
#     "w" then "s" below) and its native layouts cover similar ground.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  palette = {
    night = "#16161e";
    base = "#1a1b26";
    cyan = "#7dcfff";
    violet = "#bb9af7";
    blue = "#7aa2f7";
    muted = "#a9b1d6";
    divider = "#565f89";
    pink = "#ff007c";
    orange = "#ff9e64";
    green = "#9ece6a";
    amber = "#e0af68";
    red = "#f7768e";
  };

  # Zellij replaces entire themes. Reuse the bundled theme and give both
  # frame states its emphasis colors, changing only their base colors.
  paneTheme = pkgs.runCommand "tokyo-night-panes.kdl" { } ''
    awk '
      /tokyo-night-dark/ { sub("tokyo-night-dark", "tokyo-night-panes") }
      /frame_selected {/ { frame = 1 }
      frame && $1 == "base" { $0 = "            base \"${palette.cyan}\"" }
      { print }
      frame { block = block $0 ORS }
      frame && /}/ {
        sub("frame_selected", "frame_unselected", block)
        sub("${palette.cyan}", "${palette.divider}", block)
        printf "%s", block
        frame = 0
      }
    ' ${pkgs.zellij-unwrapped.src}/zellij-utils/assets/themes/tokyo-night-dark.kdl > "$out"
    grep -q 'base "${palette.divider}"' "$out"
  '';

  badge =
    color: label:
    "#[fg=$base,bg=${palette.${color}},bold] ${label} #[fg=${palette.${color}},bg=$night]";
  tabLabel = "{index} {name}{fullscreen_indicator}{floating_indicator}{sync_indicator}{bell_indicator}";
  divider = "#[fg=$divider,bg=$night] // ";

  prefix = "Alt Space";
  # What the terminal sends for the prefix: Escape, Space
  sendPrefix = action "Write" [
    27
    32
  ];

  # Typed builders for Zellij's KDL keybind nodes (see home-manager's toKDL:
  # _args are positional arguments, _props are key=value properties and
  # _children keeps node order, which also allows repeated node names).
  bind = keys: actions: {
    bind = {
      _args = keys;
      _children = actions;
    };
  };
  unbind = key: { unbind._args = [ key ]; };
  action = name: args: { ${name}._args = args; };
  bare = name: { ${name} = { }; };
  switchTo = mode: action "SwitchToMode" [ mode ];
  moveFocus = direction: action "MoveFocus" [ direction ];
  resize = direction: action "Resize" [ direction ];

  # Most Tmux-mode binds run one action and drop back to Normal mode.
  bindThenNormal = keys: actions: bind keys (actions ++ [ (switchTo "Normal") ]);

  # Ctrl-h/j/k/l move between panes, or between Neovim's splits when it is the
  # focused program (Neovim moves on to the next pane from its outermost split,
  # see term.lua in its config). The path is stable for the same reason as
  # zjstatus's below. The first use in a home opens a pane asking for the
  # plugin's permissions: focus it (prefix and an arrow) and press "y".
  navigate = direction: {
    MessagePlugin = {
      _args = [ "file:${config.xdg.configHome}/zellij/plugins/vim-zellij-navigator.wasm" ];
      name = "move_focus";
      payload = direction;
    };
  };

  navigationBinds = [
    (bind [ "Ctrl h" ] [ (navigate "left") ])
    (bind [ "Ctrl j" ] [ (navigate "down") ])
    (bind [ "Ctrl k" ] [ (navigate "up") ])
    (bind [ "Ctrl l" ] [ (navigate "right") ])
    (bind [ "Ctrl Shift h" ] [ (bare "GoToPreviousTab") ])
    (bind [ "Ctrl Shift l" ] [ (bare "GoToNextTab") ])
  ];

  # Every tab owns a hidden scratchpad. Show its icon only while visible.
  # Bound labels in the renderer so click targets use the same widths.
  zjstatus = pkgs.zellijPlugins.zjstatus.overrideAttrs (old: {
    src = old.src.overrideAttrs (plugin: {
      postPatch = (plugin.postPatch or "") + ''
        substituteInPlace src/widgets/tabs.rs \
          --replace-fail 'panes_for_tab.iter().any(|p| p.is_floating)' 'tab.are_floating_panes_visible' \
          --replace-fail 'content.replace("{name}", tab_name)' \
            'content.replace("{name}", &console::truncate_str(tab_name, if tab.active { 12 } else { 5 }, "…"))'
      '';
    });
  });

  metrics = pkgs.writeShellScript "zellij-metrics" (builtins.readFile ./zellij-metrics.sh);

  # zjstatus (github.com/dj95/zjstatus) replaces zellij:tab-bar so tabs,
  # mode, session, system usage and host info render in one bar in the theme's colors.
  # First launch after this changes: approve the pane's RunCommands
  # permission prompt (press "y") so the hostname and metrics widgets can run.
  statusBar = {
    pane = {
      _props = {
        size = 1;
        borderless = true;
      };
      plugin = {
        # Stable symlink instead of the store path: Zellij re-reads the
        # plugin per tab/session, so a long-lived session would otherwise
        # break once a rebuild + GC removes the old store path.
        _props.location = "file:${config.xdg.configHome}/zellij/plugins/zjstatus.wasm";

        format_left = "{mode}#[fg=$violet,bg=$night,bold] 󰌢 {session}${divider}";
        format_center = "{tabs}";
        format_right = "{command_metrics}{command_hostname}";
        format_space = "#[bg=$night]";
        format_hide_on_overlength = "true";
        border_enabled = "false";

        mode_normal = badge "blue" " NORMAL";
        mode_locked = badge "red" " LOCKED";
        mode_resize = badge "orange" "󰩨 RESIZE";
        mode_scroll = badge "green" "󰆿 SCROLL";
        mode_enter_search = badge "amber" " SEARCH";
        mode_search = badge "amber" " SEARCH";
        mode_rename_tab = badge "amber" " RENAME";
        mode_tmux = badge "pink" " PREFIX";
        mode_default_to_mode = "normal";

        tab_normal = "#[fg=$muted,bg=$night] ${tabLabel} ";
        tab_active = "#[fg=$base,bg=$cyan,bold] ${tabLabel} ";
        tab_separator = "#[fg=$divider,bg=$night]╱";
        tab_display_count = "3";
        tab_truncate_start_format = "#[fg=$muted,bg=$night]‹{count} ";
        tab_truncate_end_format = "#[fg=$muted,bg=$night] {count}›";
        tab_fullscreen_indicator = " 󰊓";
        tab_floating_indicator = " 󰖲";
        tab_sync_indicator = " ";
        tab_bell_indicator = " ";

        command_metrics_command = "${config.xdg.configHome}/zellij/metrics \"${divider}\"";
        command_metrics_format = "{stdout}";
        command_metrics_interval = "3";
        command_metrics_rendermode = "dynamic";

        command_hostname_command = "hostname";
        command_hostname_format = "#[fg=$blue,bg=$night] 󰒋 {stdout} ";
        command_hostname_interval = "0";
        command_hostname_rendermode = "static";
      }
      // lib.mapAttrs' (name: lib.nameValuePair "color_${name}") palette;
    };
  };

  # ToggleFloatingPanes cannot size the pane it reveals (new floating panes
  # default to 50%), so each tab declares its own hidden 90% floating pane.
  floatingPanes.floating_panes.pane._props = {
    x = "5%";
    y = "5%";
    width = "90%";
    height = "90%";
  };

  tabBody = [
    statusBar
    { pane = { }; }
    floatingPanes
  ];
in
{

  xdg.configFile = {
    "zellij/themes/tokyo-night-panes.kdl".source = paneTheme;
    "zellij/metrics".source = metrics;
    "zellij/plugins/zjstatus.wasm".source = zjstatus;
    "zellij/plugins/vim-zellij-navigator.wasm".source = pkgs.zellijPlugins.vim-zellij-navigator;
  };

  programs.zellij = {
    enable = true;

    settings = {
      theme = "tokyo-night-panes";
      default_mode = "normal";
      default_layout = "tmux";
      scroll_buffer_size = 10000;
      copy_clipboard = "system";
      copy_on_select = true;
      pane_frames = true;
      pane_frame_style = "titles";
      # No resurrection: restored panes wait at "Waiting to run", including
      # plain nushell ones, which zsh's exec makes look like commands.
      session_serialization = false;
    };

    # No default_tab_template: it would override the tab's hide_floating_panes,
    # so the launch tab and later tabs (new_tab_template) share one body.
    layouts.tmux.layout._children = [
      {
        tab = {
          _props.hide_floating_panes = true;
          _children = tabBody;
        };
      }
      {
        new_tab_template = {
          _props.hide_floating_panes = true;
          _children = tabBody;
        };
      }
    ];

    # Only Normal mode clears Zellij's defaults outright, so ordinary
    # shell/editor keys pass through everywhere else Zellij isn't reachable
    # via the prefix. Other modes layer overrides on top of Zellij's
    # own (already tmux-flavored) defaults instead of reimplementing them.
    # NewTab/NewPane inherit the focused pane's cwd; tabs are numbered from 1.
    settings.keybinds._children = [
      # A shared_except block elsewhere in this file does not reliably
      # reach a mode declared with clear-defaults=true (verified: only
      # bindings written directly inside a mode's own block apply to
      # it), so every bind this mode needs has to be restated here
      # instead of relying on the shared_except "locked" block below.
      {
        normal = {
          _props.clear-defaults = true;
          _children = [ (bind [ prefix ] [ (switchTo "Tmux") ]) ] ++ navigationBinds;
        };
      }

      # From any other reachable mode, the prefix jumps straight into
      # Tmux mode too (Normal already handles its own case above).
      {
        shared_except = {
          _args = [
            "normal"
            "tmux"
            "locked"
          ];
          _children = [
            (unbind "Ctrl b")
            (bind [ prefix ] [ (switchTo "Tmux") ])
          ];
        };
      }

      # Unprefixed vi-style pane navigation, shared with Neovim.
      {
        shared_except = {
          _args = [
            "move"
            "locked"
          ];
          _children = map unbind [
            "Ctrl h"
            "Ctrl j"
            "Ctrl k"
            "Ctrl l"
          ];
        };
      }
      {
        shared_except = {
          _args = [ "locked" ];
          _children = navigationBinds;
        };
      }

      {
        tmux._children = [
          (bind
            [
              "Esc"
              "Ctrl c"
            ]
            [ (switchTo "Normal") ]
          )
          (unbind "Ctrl b")
          (bindThenNormal [ prefix ] [ sendPrefix ])
          (bindThenNormal [ "c" ] [ (bare "NewTab") ])
          (bindThenNormal [ "h" ] [ (bare "ToggleTab") ])
          (bindThenNormal [ "b" ] [ (bare "GoToPreviousTab") ])
          (bindThenNormal [ "l" "%" ] [ (action "NewPane" [ "Right" ]) ])
          (bindThenNormal [ "j" "\"" ] [ (action "NewPane" [ "Down" ]) ])
          (bindThenNormal [ "k" ] [ (bare "ToggleFloatingPanes") ])
          (bindThenNormal [ "n" ] [ (bare "GoToNextTab") ])
          (bindThenNormal [ "p" ] [ (bare "GoToPreviousTab") ])
        ]
        ++ map (tabNumber: bindThenNormal [ (toString tabNumber) ] [ (action "GoToTab" [ tabNumber ]) ]) (
          lib.range 1 9
        )
        ++ [
          (bindThenNormal [ "Left" ] [ (moveFocus "Left") ])
          (bindThenNormal [ "Down" ] [ (moveFocus "Down") ])
          (bindThenNormal [ "Up" ] [ (moveFocus "Up") ])
          (bindThenNormal [ "Right" ] [ (moveFocus "Right") ])
          (bindThenNormal [ "o" ] [ (bare "FocusNextPane") ])
          (bindThenNormal [ ";" ] [ (bare "FocusLastPane") ])
          (bindThenNormal [ "z" ] [ (bare "ToggleFocusFullscreen") ])
          (bindThenNormal [ "!" ] [ (bare "BreakPane") ])
          (bindThenNormal [ "Space" ] [ (bare "NextSwapLayout") ])
          # Zellij's native close action does not ask for confirmation.
          (bindThenNormal [ "x" ] [ (bare "CloseFocus") ])
          (bindThenNormal [ "d" ] [ (bare "Detach") ])
          (bind
            [ "," ]
            [
              (switchTo "RenameTab")
              (action "TabNameInput" [ 0 ])
            ]
          )
          (bind [ "[" ] [ (switchTo "Scroll") ])
          (bindThenNormal
            [
              "w"
              "s"
            ]
            [
              {
                LaunchOrFocusPlugin = {
                  _args = [ "zellij:session-manager" ];
                  floating = true;
                  move_to_focused_tab = true;
                };
              }
            ]
          )
          # Persistent vi resize mode replaces tmux's timed repeat keys.
          (bind [ "r" ] [ (switchTo "Resize") ])
        ];
      }
      {
        resize._children = [
          (bind
            [
              "h"
              "Left"
            ]
            [ (resize "Increase Left") ]
          )
          (bind
            [
              "j"
              "Down"
            ]
            [ (resize "Increase Down") ]
          )
          (bind
            [
              "k"
              "Up"
            ]
            [ (resize "Increase Up") ]
          )
          (bind
            [
              "l"
              "Right"
            ]
            [ (resize "Increase Right") ]
          )
          (bind
            [
              "="
              "+"
            ]
            [ (resize "Increase") ]
          )
          (bind [ "-" ] [ (resize "Decrease") ])
          (bind
            [
              "Enter"
              "Esc"
              "Ctrl c"
            ]
            [ (switchTo "Normal") ]
          )
        ];
      }
      {
        renametab._children = [
          (bind [ "Enter" ] [ (switchTo "Normal") ])
          (bind
            [
              "Esc"
              "Ctrl c"
            ]
            [
              (bare "UndoRenameTab")
              (switchTo "Normal")
            ]
          )
        ];
      }
      {
        shared_among = {
          _args = [
            "scroll"
            "search"
          ];
          _children = [
            (bind
              [
                "j"
                "Down"
              ]
              [ (bare "ScrollDown") ]
            )
            (bind
              [
                "k"
                "Up"
              ]
              [ (bare "ScrollUp") ]
            )
            (bind
              [
                "Ctrl b"
                "PageUp"
              ]
              [ (bare "PageScrollUp") ]
            )
            (bind
              [
                "Ctrl f"
                "PageDown"
              ]
              [ (bare "PageScrollDown") ]
            )
            (bind [ "Ctrl u" ] [ (bare "HalfPageScrollUp") ])
            (bind [ "Ctrl d" ] [ (bare "HalfPageScrollDown") ])
            (bind [ "g" ] [ (bare "ScrollToTop") ])
            (bind [ "G" ] [ (bare "ScrollToBottom") ])
            (bind
              [ "/" ]
              [
                (switchTo "EnterSearch")
                (action "SearchInput" [ 0 ])
              ]
            )
            (bind
              [ "y" ]
              [
                (bare "Copy")
                (bare "ScrollToBottom")
                (switchTo "Normal")
              ]
            )
            (bind
              [ "e" ]
              [
                (bare "EditScrollback")
                (switchTo "Normal")
              ]
            )
            (bind
              [
                "q"
                "Esc"
                "Ctrl c"
              ]
              [
                (bare "ScrollToBottom")
                (switchTo "Normal")
              ]
            )
          ];
        };
      }
      {
        entersearch._children = [
          (bind [ "Enter" ] [ (switchTo "Search") ])
          (bind
            [
              "Esc"
              "Ctrl c"
            ]
            [ (switchTo "Scroll") ]
          )
        ];
      }
      {
        search._children = [
          (bind [ "n" ] [ (action "Search" [ "down" ]) ])
          (bind [ "N" ] [ (action "Search" [ "up" ]) ])
        ];
      }
    ];
  };

  # zjstatus (in the tmux layout above) replaces
  # zellij:tab-bar and covers what the built-in bar lacked (hostname).
  # Fingers (U/H/E and Alt-h/j/k/l/o) and tmuxinator (T) still need separate
  # Zellij integrations.
  # Scroll mode supports vi motion/search; select text with the mouse to copy.

}
