{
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
  };

}
