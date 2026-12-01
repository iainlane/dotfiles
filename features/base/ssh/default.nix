{
  config,
  hostInventories,
  lib,
  ...
}: {
  dotfiles = {
    inventorySchema = ./inventory-schema.nix;
    features.base.ssh = {
      homeManager = ./home-manager.nix;
      hosts = {
        includes = [config.dotfiles.features.base.ssh];
        checks = ./hosts-check.nix;
        homeManager = import ./hosts.nix {inherit lib hostInventories;};
      };
    };
  };
}
