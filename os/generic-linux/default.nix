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
      # The `allowUnsupportedNixpkgs` bypass in `mkSystemConfig` below
      # is only needed while system-manager does not support the
      # nixpkgs release in use. Probe the release check without the
      # flag: as soon as upstream supports the release, the probe
      # succeeds and the assertion in `mkSystemConfig` fails, so the
      # flag gets removed instead of lingering. The probe only forces
      # the check itself, not the configuration.
      bypassStillNeeded =
        !(builtins.tryEval (inputs.system-manager.lib.makeSystemConfig {
          modules = [];
        })).success;
    in {
      homeSpecialArgs = home.mkHomeSpecialArgs {
        inherit hostConfig modelCatalog pkgs pkgs-stable;
        hostInventory = hostInventories.${hostConfig.name};
        inventoryViews = inventoryViewsFor.${hostConfig.name};
        systems = systemsFor.${hostConfig.name};
      };
      home = {homeDefinition, ...}: home.mkStandaloneHome {inherit channel homeDefinition;};
      mkSystemConfig = _:
        assert lib.assertMsg bypassStillNeeded
        "system-manager now supports nixpkgs ${lib.trivial.release}: remove `allowUnsupportedNixpkgs = true` from os/generic-linux/default.nix and flake/host-assembly/checks/system-manager-packages.nix.";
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
