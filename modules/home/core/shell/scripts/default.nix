{
  config,
  pkgs,
  lib,
  ...
}:
let
  topicFile =
    if config.my.secrets.user.enable then config.sops.secrets."ntfy/topic".path else null;
  ntfy = import ./_ntfy.nix {
    inherit pkgs;
    inherit lib;
    inherit topicFile;
  };
in
{

  # Nix scripts
  home.packages = [
    # ripgrep fzf
    (import ./_rgfzf.nix {
      editor =
        if config.programs.neovim.enable then "nvim {1} +{2}" else "code --wait --goto {1}:{2}:{3}";
      inherit pkgs;
      inherit lib;
    })
    # ntfy
    ntfy
    # ntfy-done
    (import ./_ntfy-done.nix {
      inherit pkgs;
      inherit lib;
      inherit topicFile;
    })
    # schedule-claude
    (import ./_schedule-claude.nix {
      inherit pkgs;
      inherit lib;
    })
    # ssh-unlock
    (import ./_ssh-unlock.nix {
      inherit pkgs;
      inherit lib;
      cacheTtl = config.services.gpg-agent.maxCacheTtlSsh;
    })
    # shell-toggle
    (import ./_shell-toggle.nix {
      inherit pkgs;
      inherit lib;
      defaultShell = config.my.home.shell;
    })
    # wake
    (import ./_wake.nix {
      inherit pkgs;
      inherit lib;
      inherit (config.my) wakeOnLan;
    })
    # drive
    (import ./_drive.nix {
      inherit pkgs;
      inherit lib;
      # Hosts that can't decrypt user secrets keep ~/.config/drive/share.
      shareFile = if config.my.secrets.user.enable then config.sops.secrets."drive/share".path else null;
    })
  ]
  # ntfy-watch. Without the topic it would only fail once nobody is watching.
  ++ lib.optional config.my.secrets.user.enable (
    import ./_ntfy-watch.nix {
      inherit pkgs;
      inherit ntfy;
    }
  );

  sops.secrets = lib.mkIf config.my.secrets.user.enable { "drive/share" = { }; };

  my.home.agentSkills = lib.mkIf config.my.secrets.user.enable {
    ntfy-watch = ./skills/ntfy-watch;
  };

  home.shellAliases = {
    # ripgrep + fzf
    f = "rgfzf";
  };

}
