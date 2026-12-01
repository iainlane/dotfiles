{
  inputs,
  lib,
  config,
  withSystem,
  flakeContexts,
  username,
  featureResolver,
  hostInventories,
  inventoryViewsFor,
  systemsFor,
  ...
}: hostConfig: let
  sops = import ../../lib/sops.nix {inherit inputs lib;};
  home = import ../../lib/home.nix {inherit inputs lib featureResolver;};
  inherit (featureResolver) resolveFeatures;
  inherit (import ../../lib/channels.nix {inherit inputs;}) channelFor;
  inherit (import ../../lib/system.nix {inherit inputs;}) mkSystemSpecialArgs;
  inherit (config.dotfiles) modelCatalog;

  result = withSystem hostConfig.system (
    {
      pkgs,
      pkgs-stable,
      ...
    }: let
      channel = channelFor {
        inherit (hostConfig) channel;
        inherit pkgs pkgs-stable;
      };
    in {
      homeSpecialArgs = home.mkHomeSpecialArgs {
        inherit hostConfig modelCatalog pkgs pkgs-stable flakeContexts;
        hostInventory = hostInventories.${hostConfig.name};
        inventoryViews = inventoryViewsFor.${hostConfig.name};
        systems = systemsFor.${hostConfig.name};
      };
      home = {homeDefinition, ...}: home.mkStandaloneHome {inherit channel homeDefinition;};
      mkSystemConfig = _:
        assert lib.assertMsg (hostConfig.stateVersion != null)
        "Host '${hostConfig.name}' runs NixOS, so its record must set stateVersion.";
          channel.nixpkgs.lib.nixosSystem {
            inherit (hostConfig) system;
            pkgs = channel.primary;
            modules =
              [
                sops.systemSopsModule
                sops.linuxSystemSopsModule
                ./system.nix
                inputs.disko.nixosModules.disko
                inputs.sops-nix.nixosModules.sops
                inputs.lanzaboote.nixosModules.lanzaboote
                config.dotfiles.nix.substitutersModule
              ]
              ++ resolveFeatures {
                class = "nixos";
                inherit hostConfig;
              }
              ++ [hostConfig.systemModule];
            specialArgs = mkSystemSpecialArgs {
              inherit hostConfig username channel modelCatalog flakeContexts;
              hostInventory = hostInventories.${hostConfig.name};
              inventoryViews = inventoryViewsFor.${hostConfig.name};
            };
          };
    }
  );
in {
  toplevel = configuration: configuration.config.system.build.toplevel;
  systemProfile = deployLib: configuration: {
    user = "root";
    path = deployLib.activate.nixos configuration;
  };
  inherit (result) home homeSpecialArgs mkSystemConfig;
}
