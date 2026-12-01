{
  config,
  featureResolver,
  hostInventories,
  inputs,
  lib,
  ...
}: let
  topology = (import ./topology.nix {inherit lib;}) hostInventories;
in {
  imports = [./embeddings ./publishers ./server-backup ./skills];
  dotfiles = {
    inventorySchema = ./inventory-schema.nix;
    inventoryViews.agentsview = topology.viewFor;
    flakeSystem.includes = [config.dotfiles.features.agentsview];
    features = {
      agentsview = import ./client.nix {inherit config featureResolver inputs lib topology;};
      agentsview-server = import ./server.nix {inherit config lib;};
    };
  };
}
