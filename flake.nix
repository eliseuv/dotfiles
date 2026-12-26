{

  description = "evf's dotfiles";

  nixConfig = {

    substituters = [
      "https://cache.nixos.org"
      "https://nix-community.cachix.org"
    ];

    trusted-substituters = [
      "https://cache.nixos.org"
      "https://nix-community.cachix.org"
    ];

    trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];

  };

  inputs = {

    nixpkgs.url = "nixpkgs/nixos-unstable";

    # Stable Nixpkgs
    nixpkgs-stable.url = "nixpkgs/nixos-26.05";

    # Nixpkgs master, used for packages that need to track upstream releases
    # more closely than nixos-unstable does (e.g. claude-code)
    nixpkgs-master.url = "github:NixOS/nixpkgs/master";

    # Home Manager
    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Nix Index Database
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # SOPS Nix
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Cache compiled dependencies for local Rust services.
    crane.url = "github:ipetkov/crane";

    # Fenix
    fenix = {
      url = "github:nix-community/fenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Spicetify
    spicetify-nix = {
      url = "github:Gerg-L/spicetify-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # YT-X
    yt-x = {
      url = "github:Benexl/yt-x";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Catppuccin
    catppuccin.url = "github:catppuccin/nix";

    # Declarative Minecraft servers (wheatley)
    nix-minecraft = {
      url = "github:Infinidoge/nix-minecraft";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Aven task manager: upstream's per-release flake wrapping the static
    # prebuilt binary, instead of the source flake whose ~7 min Rust build
    # reran on every nixpkgs bump. Use a versioned archive: a moving latest
    # URL can change underneath the lock hash. Bump the version here, then
    # run `nix flake update aven`.
    aven = {
      url = "https://github.com/raine/aven/releases/download/v0.1.58/aven-nix.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # clear replacement with glyph streams
    matrixclear = {
      url = "github:eliseuv/matrixclear";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Live systemd unit tree on the boot console. Built from source: its
    # nixConfig Cachix isn't trusted here, and following our nixpkgs would
    # miss it anyway.
    bootvine = {
      url = "git+https://codeberg.org/wvhulle/bootvine";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Firefox userChrome base; local tweaks are appended from
    # modules/home/desktop/browser/firefox/userChrome-overrides.css
    firefox-qutebrowser-userchrome = {
      url = "github:Dook97/firefox-qutebrowser-userchrome";
      flake = false;
    };

    # PATCH(kondo-nested-projects): kondo with --nested; built by overriding
    # nixpkgs' kondo in modules/home/core/maintenance/kondo.nix
    kondo = {
      url = "github:eliseuv/kondo";
      flake = false;
    };

  };

  outputs =
    { nixpkgs, ... }@inputs:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };

      # Imported once here and shared via extraSpecialArgs, rather than
      # re-imported (and re-evaluated) by every module that needs it
      pkgs-master = import inputs.nixpkgs-master {
        inherit system;
        config.allowUnfree = true;
      };

      hosts = import ./lib { inherit inputs system pkgs pkgs-master; };

      patches = import ./lib/patches.nix {
        inherit (nixpkgs) lib;
        inherit pkgs;
        inherit (hosts) nixosConfigurations homeConfigurations;
      };
    in
    {

      packages.${system} =
        let
          ledgerWeb = import ./pkgs/ledger-web {
            inherit pkgs;
            inherit (inputs) crane;
          };
        in
        {
          ledger-web-bin = ledgerWeb.bin;
          ledger-web-ui = ledgerWeb.webUi;
          patches-index = patches.index;
        };

      checks.${system} = {
        patches-index = patches.check;
        # svcctl's unit tests, against the interpreter its service runs on.
        dashboard = pkgs.runCommand "dashboard-tests" { nativeBuildInputs = [ pkgs.python3 pkgs.git ]; } ''
          cp -r ${
            nixpkgs.lib.fileset.toSource {
              root = ./.;
              fileset = nixpkgs.lib.fileset.unions [
                ./tests
                ./modules/home/core/shell/ai/ai-resume.py
                ./modules/nixos/homelab/dashboard/switches.json
                ./modules/nixos/services/host_status.py
                (nixpkgs.lib.fileset.fileFilter (file: file.hasExt "py") ./modules/nixos/homelab/dashboard)
              ];
            }
          } src
          chmod -R u+w src
          cd src
          python3 -m unittest discover -s tests
          touch $out
        '';
      };

      inherit (hosts) nixosConfigurations homeConfigurations;

    };

}
