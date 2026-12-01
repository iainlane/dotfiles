{
  inputs,
  lib,
  ...
}: let
  inherit (import ../../lib/discovery.nix {inherit lib;}) importNixFiles;

  nixpkgsConfig = import ../../lib/nixpkgs-config.nix;
in {
  config = {
    perSystem = {system, ...}: let
      mkPkgs = nixpkgs: overlays:
        import nixpkgs {
          inherit system overlays;
          config = nixpkgsConfig;
        };

      # The nixpkgs flake's `legacyPackages` reads `config` and overlays from
      # the user's environment when evaluation is impure.
      upstreamPackageSets = {
        nixpkgs = mkPkgs inputs.nixpkgs [];
        nixpkgs-stable = mkPkgs inputs.nixpkgs-stable [];
      };

      # The upstream sets belong to this system. A nested package set for
      # another platform, such as one in `pkgsCross`, applies the same
      # overlays, and must not receive this system's sets.
      upstreamPackageSetsFor = final:
        if final.stdenv.hostPlatform.system == system
        then upstreamPackageSets
        else throw "The upstream package sets are for ${system}, but a package set for ${final.stdenv.hostPlatform.system} asked for them.";

      # Discovered from `overlays/*.nix` in sorted order. Each overlay function
      # receives the arguments that it requests from `inputs`, `system` and
      # `upstreamPackageSetsFor`.
      overlays = importNixFiles ../../overlays {inherit inputs system upstreamPackageSetsFor;};

      pkgs = mkPkgs inputs.nixpkgs overlays;
      pkgs-stable = mkPkgs inputs.nixpkgs-stable overlays;
    in {
      _module.args = {inherit pkgs pkgs-stable;};
      dotfiles.shared = {inherit pkgs pkgs-stable;};
    };
  };
}
