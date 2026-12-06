{
  inputs,
  lib,
  config,
  withSystem,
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
  inherit (import ../../lib/system.nix {inherit inputs lib featureResolver;}) mkSystemSpecialArgs;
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
        inherit hostConfig modelCatalog pkgs pkgs-stable;
        hostInventory = hostInventories.${hostConfig.name};
        inventoryViews = inventoryViewsFor.${hostConfig.name};
        systems = systemsFor.${hostConfig.name};
      };
      home = {homeDefinition, ...}: home.mkStandaloneHome {inherit channel homeDefinition;};
      mkSystemConfig = _:
        inputs.system-manager.lib.makeSystemConfig {
          # system-manager still targets nixpkgs 26.11 and has no
          # release-27.05 branch, while nix-darwin on master already
          # requires nixpkgs 27.05. Bypass its release check until
          # upstream cuts a 27.05 branch.
          allowUnsupportedNixpkgs = true;
          modules =
            [
              ./nixpkgs.nix
              sops.systemSopsModule
              sops.linuxSystemSopsModule
              ./system.nix
              inputs.sops-nix.nixosModules.sops
              config.dotfiles.nix.substitutersModule
            ]
            ++ resolveFeatures {
              class = "systemManager";
              inherit hostConfig;
            }
            ++ [hostConfig.systemModule];
          # Special arguments take precedence over the `pkgs` that system-manager
          # imports into `_module.args`, so its own package set is never
          # evaluated.
          specialArgs =
            mkSystemSpecialArgs {
              inherit hostConfig username channel modelCatalog;
              hostInventory = hostInventories.${hostConfig.name};
              inventoryViews = inventoryViewsFor.${hostConfig.name};
            }
            // {pkgs = channel.unstable;};
        };
    }
  );
in rec {
  deployment = {
    # sudo-rs can remove the Nix binaries from PATH; a login shell loads the
    # nix-daemon profile before activation.
    sudo = "sudo -S -i -u";
  };
  toplevel = configuration: configuration.config.build.toplevel;
  systemProfile = deployLib: configuration: {
    user = "root";
    path = deployLib.activate.custom (toplevel configuration) "$PROFILE/bin/activate";
  };
  inherit (result) home homeSpecialArgs mkSystemConfig;
}
