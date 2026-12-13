{
  config,
  lib,
  pkgs,
  pkgs-master,
  ...
}:
{

  home.packages = [ pkgs.bubblewrap ];

  programs.codex = {
    enable = true;

    # nixos-unstable lags upstream releases for this package; track
    # nixpkgs master instead
    package = pkgs-master.codex;

    rules.system-test =
      lib.mkIf
        (
          config.my.services.dotfilesSwitch.enable
          && config.my.services.dotfilesSwitch.allowPrimaryUserTest
          && config.home.username == config.my.host.primaryUser
        )
        ''
          prefix_rule(
            pattern = [["systemctl", "/run/current-system/sw/bin/systemctl"], "start", ["dotfiles-system-test.service", "dotfiles-system-test"]],
            decision = "prompt",
            justification = "Ask the user before each live NixOS test and Home Manager activation.",
            match = ["systemctl start dotfiles-system-test.service", "/run/current-system/sw/bin/systemctl start dotfiles-system-test"],
            not_match = ["systemctl status dotfiles-system-test.service", "systemctl start dotfiles-switch.service"],
          )
        '';
  };

}
