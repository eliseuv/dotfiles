{
  config,
  lib,
  pkgs,
  ...
}:
let
  tmuxinator-cwd = pkgs.writeShellScript "tmuxinator-cwd" ''
    set -euo pipefail

    dir="$1"
    if [ ! -d "$dir" ]; then
      ${pkgs.tmux}/bin/tmux display-message "Error: Directory $dir does not exist"
      exit 1
    fi

    cd "$dir"

    # Find potential tmuxinator configurations
    files=()
    if [ -f "$dir/.tmuxinator.yml" ]; then
      files+=("$dir/.tmuxinator.yml")
    fi
    if [ -f "$dir/.tmuxinator.yaml" ]; then
      files+=("$dir/.tmuxinator.yaml")
    fi

    # Glob for other *.tmuxinator.yml/yaml files
    # Temporarily disable exit on error for globs that might not match
    set +e
    for f in "$dir"/*.tmuxinator.yml "$dir"/*.tmuxinator.yaml; do
      if [ -f "$f" ]; then
        files+=("$f")
      fi
    done

    if [ -d "$dir/.tmuxinator" ]; then
      for f in "$dir/.tmuxinator"/*.yml "$dir/.tmuxinator"/*.yaml; do
        if [ -f "$f" ]; then
          files+=("$f")
        fi
      done
    fi
    set -e

    # De-duplicate files based on absolute paths
    unique_files=()
    for f in "''${files[@]}"; do
      abs_f=$(realpath "$f")
      duplicate=false
      for uf in "''${unique_files[@]}"; do
        if [ "$uf" = "$abs_f" ]; then
          duplicate=true
          break
        fi
      done
      if ! $duplicate; then
        unique_files+=("$abs_f")
      fi
    done

    num_files=''${#unique_files[@]}

    if [ "$num_files" -eq 0 ]; then
      ${pkgs.tmux}/bin/tmux display-message "No tmuxinator configuration files found in $dir"
      exit 0
    elif [ "$num_files" -eq 1 ]; then
      file="''${unique_files[0]}"
      ${pkgs.tmux}/bin/tmux display-message "Launching tmuxinator: \$(basename "$file")"
      if ! ${pkgs.tmuxinator}/bin/tmuxinator start -p "$file" --append; then
        ${pkgs.tmux}/bin/tmux display-message "Error: Failed to start tmuxinator for $file"
      fi
    else
      # Prompt the user with a tmux menu
      menu_args=(-T "Select Tmuxinator Config" -x P -y P)
      keys=(1 2 3 4 5 6 7 8 9 a b c d e f g h i j k l m n o p q r s t u v w x y z)
      idx=0
      for f in "''${unique_files[@]}"; do
        # Extract relative path to $dir
        rel_name="''${f#"$dir"/}"
        key="''${keys[$idx]:-}"
        
        # Command to run when selected
        cmd="run-shell -b 'cd \"$dir\" && ${pkgs.tmuxinator}/bin/tmuxinator start -p \"$f\" --append'"
        
        menu_args+=("$rel_name" "$key" "$cmd")
        idx=$((idx + 1))
      done
      
      ${pkgs.tmux}/bin/tmux display-menu "''${menu_args[@]}"
    fi
  '';
  # Prints the pid of the pane's foreground process group leader: the same
  # process tmux reports as #{pane_current_command}, so a backgrounded ssh or
  # a ProxyJump child is never mistaken for it.
  paneForegroundPid = ''
    pane_foreground_pid() {
      local stat
      stat=$(< "/proc/$1/stat") || return 1
      # Fields after the parenthesised comm: state ppid pgrp session tty tpgid
      read -r _ _ _ _ _ tpgid _ <<< "''${stat##*) }"
      printf '%s\n' "$tpgid"
    }
  '';

  # Split (or open a window) where the pane is: if its foreground process is
  # ssh, the new pane reruns that exact ssh command line instead of starting
  # a local shell.
  tmuxSshAwareSplit = pkgs.writeShellScript "tmux-ssh-aware-split" ''
    set -euo pipefail
    ${paneForegroundPid}
    tmux_command=$1 pane_id=$2 pane_pid=$3 pane_path=$4
    shift 4

    remote_argv=()
    if foreground=$(pane_foreground_pid "$pane_pid") \
      && mapfile -d "" -t argv < "/proc/$foreground/cmdline" 2>/dev/null \
      && [ "''${#argv[@]}" -gt 1 ] && [ "$(basename -- "''${argv[0]}")" = ssh ]; then
      remote_argv=("''${argv[@]}")
    fi

    exec ${lib.getExe pkgs.tmux} "$tmux_command" -t "$pane_id" -c "$pane_path" "$@" "''${remote_argv[@]}"
  '';

  # Effective uid of the pane's foreground process, for the root indicator.
  tmuxPaneEuid = pkgs.writeShellScript "tmux-pane-euid" ''
    ${paneForegroundPid}
    foreground=$(pane_foreground_pid "$1") || exit 0
    while read -r key _ euid _; do
      [ "$key" = Uid: ] && printf '%s\n' "$euid" && break
    done < "/proc/$foreground/status"
  '';

  sshAwareSplit =
    tmuxCommand: flags:
    "run-shell -b \"${tmuxSshAwareSplit} ${tmuxCommand} '#{pane_id}' '#{pane_pid}' #{q:pane_current_path} ${flags}\"";
in
{

  programs.tmux = {
    enable = true;
    # The same in all multiplexers; Ctrl+b is page-up in Neovim and
    # backgrounds a task in Claude Code
    prefix = "M-Space";
    keyMode = "vi";
    terminal = "tmux-256color";
    escapeTime = 0;
    focusEvents = true;
    # Without it the terminal turns the wheel into arrow keys, which page
    # through prompt history in Claude Code
    mouse = true;
    baseIndex = 1;
    clock24 = true;
    historyLimit = 10000;
    newSession = true;
    plugins = with pkgs; [
      tmuxPlugins.sensible
      tmuxPlugins.vim-tmux-navigator
      {
        plugin = tmuxPlugins.fingers;
        extraConfig = ''
          # Match URLs
          bind U run -b "#{@fingers-cli} start #{pane_id} --patterns url"
          # Match SHA256 hashes
          set -g @fingers-pattern-sha256 "sha256-[a-zA-Z0-9+/]{43}="
          bind H run -b "#{@fingers-cli} start #{pane_id} --patterns sha256"
          # Edit file with the configured editor
          bind E run -b "#{@fingers-cli} start #{pane_id} --patterns path --main-action '${
            if config.programs.neovim.enable then "xargs tmux new-window nvim" else "xargs code --wait"
          }'"
          # Target adjacent panes
          bind -n M-h run -b "#{@fingers-cli} start {left-of}"
          bind -n M-j run -b "#{@fingers-cli} start {down-of}"
          bind -n M-k run -b "#{@fingers-cli} start {up-of}"
          bind -n M-l run -b "#{@fingers-cli} start {right-of}"
          bind -n M-o run -b "#{@fingers-cli} start {last}"
        '';
      }
      {
        plugin = tmuxPlugins.tmux-floax;
        extraConfig = ''
          set -g @floax-bind 'k'
          set -g @floax-width '90%'
          set -g @floax-height '90%'
        '';
      }
      {
        plugin = tmuxPlugins.catppuccin;
        extraConfig = ''
          set -g @catppuccin_flavor "${config.my.theme.flavor}"
          set -g @catppuccin_window_status_style "rounded"

          set -g status-right-length 100
          set -g status-left-length 100
          set -g status-left ""
          # State indicators: prefix pending, panes synchronized, session
          # shared with another client, foreground process running as root
          set -g status-right "#{?client_prefix,#[fg=#{@thm_peach}]⌨ ,}"
          set -ag status-right "#{?pane_synchronized,#[fg=#{@thm_yellow}]⚏ ,}"
          set -ag status-right "#{?session_many_attached,#[fg=#{@thm_teal}]⚇ ,}"
          set -ag status-right "#{?#{==:#(${tmuxPaneEuid} #{pane_pid}),0},#[fg=#{@thm_red}#,bold]! ,}"
          set -ag status-right "#[default]#{E:@catppuccin_status_application}"
          set -ag status-right "#{E:@catppuccin_status_session}"
          set -ag status-right "#{E:@catppuccin_status_uptime}"
        '';
      }
    ];
    extraConfig = ''
      # Clipboard integration
      set -s set-clipboard external

      # Fix Neovim colors
      set -sg terminal-overrides ",*:RGB"

      # Pass modified keys (e.g. Shift+Enter, Shift+Space) through to apps.
      # Without this tmux collapses them to the plain key. csi-u format is
      # what Claude Code / kitty-protocol apps expect.
      set -s extended-keys on
      set -s extended-keys-format csi-u
      set -as terminal-features ",*:extkeys"

      # Image rendering: let kitty graphics escapes reach the outer terminal.
      # "on" rather than "all" so hidden panes can't leave stray images.
      set -g allow-passthrough on
      # Expose the outer terminal's identity so apps can detect graphics support
      set -ga update-environment TERM
      set -ga update-environment TERM_PROGRAM

      # Vim-style selection in copy mode (stock vi mode uses Space/Enter)
      bind -T copy-mode-vi v send -X begin-selection
      bind -T copy-mode-vi C-v send -X rectangle-toggle
      bind -T copy-mode-vi y send -X copy-selection-and-cancel
      bind -T copy-mode-vi H send -X start-of-line
      bind -T copy-mode-vi L send -X end-of-line

      # Keep window numbers contiguous, name the outer terminal after the
      # session, and flag background windows with output in the status bar
      set -g renumber-windows on
      set -g set-titles on
      setw -g monitor-activity on
      set -g visual-activity off

      # Cleaner panes separator
      set -g pane-border-lines simple

      # Resize mode, as in zellij and herdr: stay in the key table until Escape
      # (or any key it does not bind)
      bind r switch-client -T resize
      bind -T resize h resize-pane -L 5 \; switch-client -T resize
      bind -T resize j resize-pane -D 5 \; switch-client -T resize
      bind -T resize k resize-pane -U 5 \; switch-client -T resize
      bind -T resize l resize-pane -R 5 \; switch-client -T resize
      bind -T resize Escape switch-client -T root

      # Increase repeat time to send multple commands a time
      set -sg repeat-time 1000

      # Last window
      bind h last-window

      # Open new windows and panes in cwd. Splits of a pane running ssh
      # reconnect to the same host; new windows always start local, which
      # keeps one way out of a remote pane.
      bind c new-window -c "#{pane_current_path}"
      bind l ${sshAwareSplit "split-window" "-h"}
      bind j ${sshAwareSplit "split-window" "-v"}

      # Launch tmuxinator config from cwd (or prompt if multiple)
      bind T run-shell -b "${tmuxinator-cwd} '#{pane_current_path}'"

      # Ctrl-Shift vim keys to switch windows
      bind -n C-S-h previous-window
      bind -n C-S-l next-window

      # Status bar on top
      set -g status-position top
    '';

    tmuxinator.enable = true;
  };

  home.shellAliases = {
    t = "tmux attach || tmux new-session";
    ta = "tmux attach -t";
    tn = "tmux new-session";
    tl = "tmux list-sessions";
  };
  my.home.nuCommands.t = ''
    def t [] { try { ^tmux attach } catch { ^tmux new-session } }
  '';

  # Session mamanger
  programs.smug = {
    enable = true;
  };

}
