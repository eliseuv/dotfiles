# Builds the flake's configurations. Every directory under hosts/ is a host;
# everything else about it (users, nixpkgs branch, features) comes from its
# options, set in hosts/<name>/default.nix.
{
  inputs,
  system,
  pkgs,
}:
let
  inherit (inputs.nixpkgs) lib;

  homePackagePins = lib.importJSON ../home-package-pins.json;
  masterPackages = import inputs.nixpkgs-master {
    inherit system;
    config.allowUnfree = true;
  };
  homePackageOverlay = _: _: builtins.mapAttrs (name: _: masterPackages.${name}) homePackagePins;

  # Every .nix file under `dir`, except helpers named _*.nix
  importTree =
    dir:
    lib.filter (path: lib.hasSuffix ".nix" path && !lib.hasPrefix "_" (baseNameOf path)) (
      lib.filesystem.listFilesRecursive dir
    );

  hostNames = lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../hosts)
  );

  # Option declarations, user facts and the host's spec: part of both the
  # NixOS and the Home Manager evaluation, so they agree on every `my.*` value
  sharedModules =
    hostName:
    importTree ../modules/shared
    ++ importTree ../users
    ++ [
      ../hosts/${hostName}/default.nix
      { my.host.name = hostName; }
    ];

  # Host-specific raw configuration, for whatever has no option
  ifExists = path: lib.optional (builtins.pathExists path) path;

  # Only the shared layer, evaluated once per host: for what the flake needs
  # to know before it can pick a nixpkgs or enumerate users, and, as
  # `hostSpecs`, for one host's system to read what the others enable (the
  # homelab dashboard's tiles) without evaluating their whole systems.
  hostSpecs = lib.genAttrs hostNames (
    hostName:
    (lib.evalModules {
      modules = sharedModules hostName;
      specialArgs = { inherit pkgs; };
    }).config.my
  );
  hostFacts = hostName: hostSpecs.${hostName}.host;

  mkSystem =
    hostName:
    let
      nixpkgs =
        {
          unstable = inputs.nixpkgs;
          stable = inputs.nixpkgs-stable;
        }
        .${(hostFacts hostName).channel};
    in
    nixpkgs.lib.nixosSystem {
      inherit system;
      specialArgs = { inherit inputs hostSpecs; };
      modules =
        sharedModules hostName
        ++ importTree ../modules/nixos
        ++ [ ../hosts/${hostName}/hardware.nix ]
        ++ ifExists ../hosts/${hostName}/system.nix;
    };

  mkHome =
    user: hostName:
    inputs.home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      extraSpecialArgs = { inherit inputs; };
      modules =
        sharedModules hostName
        ++ importTree ../modules/home
        ++ ifExists ../hosts/${hostName}/home.nix
        # One user's departures from the host spec, which is otherwise every
        # user's (and what NixOS installs). Values the spec sets need mkForce.
        ++ ifExists ../hosts/${hostName}/home-${user}.nix
        ++ [
          {
            nixpkgs.overlays = lib.mkIf (homePackagePins != { }) [ homePackageOverlay ];
            home = {
              username = user;
              homeDirectory = "/home/${user}";
            };
          }
        ];
    };
in
{

  nixosConfigurations = lib.genAttrs hostNames mkSystem;

  homeConfigurations = lib.listToAttrs (
    lib.concatMap (
      hostName:
      map (user: {
        name = "${user}@${hostName}";
        value = mkHome user hostName;
      }) (hostFacts hostName).users
    ) hostNames
  );

}
