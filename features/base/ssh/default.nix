{
  config,
  hostInventories,
  lib,
  ...
}: let
  destinations = lib.mapAttrs (_: inventory: inventory.ssh.destination) hostInventories;
in {
  flake.sshDestinations = destinations;

  dotfiles = {
    inventorySchema = ./inventory-schema.nix;
    features.base.ssh = {
      checks = ./hosts-check.nix;
      homeManager = ./home-manager.nix;
      hosts = {
        includes = [config.dotfiles.features.base.ssh];
        homeManager = import ./hosts.nix {inherit lib destinations;};
      };
    };
  };
}
