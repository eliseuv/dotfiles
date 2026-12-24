{ pkgs, ... }:
{

  programs.zsh.enable = true;
  users.defaultUserShell = pkgs.zsh;

  # set-environment overwrites variables such as EDITOR and PATH. A terminal
  # inherits Home Manager's source guard from the session but not NixOS's, so
  # without this its shell keeps the system values.
  environment.extraInit = ''
    unset __HM_SESS_VARS_SOURCED
  '';

  # Default programs
  programs = {

    git.enable = true;

    vim = {
      enable = true;
      defaultEditor = true;
    };

    gnupg.agent = {
      enable = true;
      enableSSHSupport = true;
    };

  };

  environment.systemPackages = with pkgs; [

    # Compilers
    clang
    gcc
    gfortran

  ];

}
