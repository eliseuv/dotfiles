# The unattended push identity of dotfiles-switch.service and the dashboard's
# Push config (homelab/dashboard/config_push.py): this host's own GitHub
# deploy key, never the primary user's agent or SSH config.
#
# `sshCommand` is for GIT_SSH_COMMAND. `-F /dev/null` and IdentityAgent=none
# keep every personal identity and ssh option out, IdentitiesOnly=yes offers
# the deploy key alone, and the host key is pinned so a first connection
# can't be hijacked. Interactive Git is untouched: nothing here changes the
# repository's remote or the user's SSH setup.
{
  config,
  pkgs,
}:
let
  secret = "dotfiles/deploy-key";
  keyPath = config.sops.secrets.${secret}.path;
  knownHosts = pkgs.writeText "dotfiles-deploy-known-hosts" ''
    github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
  '';
in
{
  inherit secret keyPath;
  # The one repository the key may be used for.
  pushUrl = "git@github.com:eliseuv/dotfiles.git";
  sshCommand = builtins.concatStringsSep " " [
    "ssh -F /dev/null"
    "-i ${keyPath}"
    "-o IdentitiesOnly=yes"
    "-o IdentityAgent=none"
    "-o ForwardAgent=no"
    "-o BatchMode=yes"
    "-o StrictHostKeyChecking=yes"
    "-o UserKnownHostsFile=${knownHosts}"
    "-o GlobalKnownHostsFile=/dev/null"
    "-o ConnectTimeout=8"
  ];
}
