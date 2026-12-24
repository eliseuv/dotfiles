{
  config,
  pkgs,
  lib,
  ...
}:
{

  programs.zsh = {
    enable = true;
    syntaxHighlighting.enable = true;
    enableCompletion = true;
    autosuggestion = {
      enable = true;
      strategy = [
        "history"
        "completion"
      ];
    };
    enableVteIntegration = true;
    defaultKeymap = "emacs";
    history = {
      append = true;
      extended = true;
      expireDuplicatesFirst = true;
      ignoreAllDups = true;
      ignoreSpace = true;
      save = 1000000;
      size = 1000000;
    };
    # In .zshenv, for the shells that never read .zshrc: ssh commands, scripts,
    # coding agents
    envExtra = lib.mkIf config.my.secrets.user.enable ''
      if [[ -z $NTFY_TOPIC && -r ${config.sops.secrets."ntfy/topic".path} ]]; then
        export NTFY_TOPIC=$(<${config.sops.secrets."ntfy/topic".path})
      fi
    '';
    initContent = lib.mkMerge [

      # Ahead of the rest, so a shell zsh hands over to inherits them
      (lib.mkIf config.my.secrets.user.enable (
        lib.mkOrder 220 ''
          export ALPHAVANTAGE_API_KEY=$(<${config.sops.secrets."alphavantage/api-key".path})
          export DEEPSEEK_API_KEY=$(<${config.sops.secrets."deepseek/api-key".path})
          export GEMINI_API_KEY=$(<${config.sops.secrets."gemini/api-key".path})
          export OPENWEATHER_API_KEY=$(<${config.sops.secrets."openweather/api-key".path})
          export QUANDL_API_KEY=$(<${config.sops.secrets."quandl/api-key".path})
        ''
      ))

      # Hand over to the selected shell (my.home.shell, or shell-toggle's
      # override) before anything slow. The
      # parent check keeps a zsh started from nu in zsh; a variable would leak
      # into the panes of a multiplexer started from nu. With a command to run
      # (zsh -ic, as editors use to read the environment) zsh stays.
      (lib.mkOrder 250 ''
        if [[ -o interactive && -t 0 && -t 1 && -z $ZSH_EXECUTION_STRING && $TERM != dumb ]] \
          && [[ "$(</proc/$PPID/comm)" != nu ]]; then
          () {
            local choice=
            [[ -r $1 ]] && read -r choice <$1
            [[ $choice == (zsh|nushell) ]] || choice=${config.my.home.shell}
            [[ $choice == nushell ]] && exec ${lib.getExe config.programs.nushell.package}
          } ''${XDG_STATE_HOME:-$HOME/.local/state}/interactive-shell
        fi
      '')

      (''
        bindkey '^ ' autosuggest-accept
        bindkey  "^[[H"   beginning-of-line
        bindkey  "^[[F"   end-of-line
        bindkey  "^[[3~"  delete-char
        # tmux drops fastfetch's unwrapped kitty graphics, and kitty-icat is
        # unreliable there (oversized in splits, lost before the client attaches)
        if [[ -n $TMUX ]]; then
          ${lib.getExe pkgs.fastfetch} --logo-type builtin
        else
          ${lib.getExe pkgs.fastfetch}
        fi
      '')

    ];
    oh-my-zsh = {
      enable = true;
      # Ahead of plugins other modules add (direnv)
      plugins = lib.mkBefore [
        "git"
        "git-auto-fetch"
      ];
    };
  };

}
