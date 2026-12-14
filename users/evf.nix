{ ... }:
{

  my.users.evf = {
    # Pinned (to the uid it already has) so units can name evf's user
    # manager and runtime dir at eval time (see nixos/services/ttyd.nix).
    uid = 1000;
    linger = true;
    sshAuthorizedKeys = [
      # Phone
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFKCVcRHv1Uog9rTf0OCzkTH/oQ/313ZLLy+ISkp1wgh evf@conduit"
    ];
    git.email = "hello@eliseuv.dev";
  };

}
