{config, ...}: {
  dotfiles.features.hermes.agentsview = {
    includes = with config.dotfiles.features; [hermes agentsview agentsview.publishers];
    checks = import ./inventory-check.nix {schema = config.dotfiles.inventorySchema;};
    inventory = ./inventory.nix;
    systemManager = [
      ./options.nix
      ./system-manager.nix
    ];
  };
}
