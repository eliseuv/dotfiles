{ config, lib, ... }:
{

  users.users = lib.genAttrs config.my.host.users (
    name:
    let
      user = config.my.users.${name};
    in
    {
      isNormalUser = true;
      inherit (user) description;
      extraGroups = [
        "wheel"
        "networkmanager"
        "libvirtd"
        "dotfiles"
      ];
      openssh.authorizedKeys.keys = user.sshAuthorizedKeys;
    }
    // lib.optionalAttrs (user.uid != null) { inherit (user) uid; }
    // lib.optionalAttrs user.linger { linger = true; }
  );

  users.groups.dotfiles = { };

  nix.settings = {
    trusted-users = [
      "root"
      "@wheel"
    ];
    # Also in flake.nix's nixConfig, which only applies once a user approves
    # it; that one covers builds before the first switch.
    substituters = [ "https://nix-community.cachix.org" ];
    trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };

}
