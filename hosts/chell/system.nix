{ lib, ... }:
{

  # kanata remaps every keyboard for every user (Esc types a backtick), which
  # would greet dani with a broken Esc; evf gets caps:escape per session
  # instead (home-evf.nix).
  services.kanata.enable = lib.mkForce false;

  # Shared with wheatley, whose nginx hands it to her Pluto as a cookie.
  sops.secrets."pluto/secret".sopsFile = ../../secrets/shared/pluto-chell.yaml;

  # 16 threads but 16 GiB: the defaults (a job per thread, each using every
  # thread) can exhaust memory on a large Rust build, the likely cause of a
  # hang during a home switch. At most 2 jobs of 4 threads each.
  nix.settings = {
    max-jobs = 2;
    cores = 4;
  };

}
