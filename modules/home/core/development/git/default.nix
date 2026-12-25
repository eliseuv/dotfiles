# Forges and TUIs around git; git itself is configured in git.nix.
{ config, pkgs, ... }:
{

  home.packages = [
    # GitLab CLI
    pkgs.glab
    # Clones third-party repos as <root>/<host>/<owner>/<repo>; `ghq list`
    # scans that tree, so it is the index of what is cloned
    pkgs.ghq
  ];

  programs.git.settings.ghq.root = "${config.home.homeDirectory}/Projects/third-party";

  programs = {

    # GitHub CLI
    gh = {
      enable = true;
      settings = {
        git_protocol = "ssh";
        prompt = "enabled";
        pager = "bat";
        aliases = {
          co = "pr checkout";
          pv = "pr view";
        };
      };
    };

    # TUIs
    gitui.enable = true;
    lazygit = {
      enable = true;
      settings = {
        update.method = "never";
        git = {
          diffRenderers = [
            {
              command = "delta --dark --paging=never";
            }
          ];
        };
      };
    };

  };

  # Unlock the SSH keys first: a passphrase prompt from pinentry-curses during
  # a push would otherwise fight lazygit for the tty and corrupt its input.
  # '&&' because a failed unlock leaves every fetch and push inside lazygit
  # spawning pinentry over its screen; ssh-unlock succeeds with no keys.
  home.shellAliases.gg = "ssh-unlock >/dev/null && lazygit";
  my.home.nuCommands.gg = ''
    def --wrapped gg [...args] {
      ^ssh-unlock o> /dev/null
      ^lazygit ...$args
    }
  '';

}
