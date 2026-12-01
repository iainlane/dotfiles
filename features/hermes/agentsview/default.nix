{config, ...}: {
  dotfiles.features.hermes.agentsview = {
    includes = with config.dotfiles.features; [hermes agentsview agentsview.publishers];
    inventory = ./inventory.nix;
    systemManager = [
      ./options.nix
      ./system-manager.nix
    ];
  };
}
