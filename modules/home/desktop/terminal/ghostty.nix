{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Tiling sessions draw no window decorations; GNOME expects the client to
  decorated = config.my.desktop.defaultSession == "gnome";
in
{

  config = lib.mkIf config.my.desktop.enable {

    home.packages = [ config.my.theme.monoFont.package ];

    # Its ssh wrapper (shell-integration-features below). Ghostty injects this
    # only into a shell it starts itself, and it starts zsh.
    # GHOSTTY_SHELL_FEATURES is only set in shells Ghostty spawns (not in tmux
    # panes or ssh logins), and the integration reads it without `?`, so its
    # sudo/ssh wrappers fail elsewhere unless it defaults to empty.
    programs.nushell.extraConfig = ''
      $env.GHOSTTY_SHELL_FEATURES = ($env.GHOSTTY_SHELL_FEATURES? | default "")
      source ${config.programs.ghostty.package}/share/ghostty/shell-integration/nushell/vendor/autoload/ghostty.nu
      use ghostty *
    '';

    programs.ghostty = {
      enable = true;
      enableZshIntegration = true;
      installBatSyntax = true;
      installVimSyntax = true;
      settings = {
        theme = "TokyoNight";
        font-family = config.my.theme.monoFont.name;
        font-size = 9;
        font-feature = "+calt, +liga, +dlig";
        cursor-style = "block";
        mouse-hide-while-typing = true;
        window-decoration = if decorated then "auto" else "none";
        scrollback-limit = 100000000; # ~100mb per terminal
        keybind = [
          # Remove default fullscreen bind
          "ctrl+enter=unbind"
          # Quake-style terminal
          "global:ctrl+backquote=toggle_quick_terminal"
        ];
        shell-integration-features = [
          "ssh-env"
          "ssh-terminfo"
        ];
      };
    };

  };

}
