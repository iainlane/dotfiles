{featureResolver, ...}: let
  inherit (featureResolver) when isStable isUnstable;
  common = import ./common.nix;
in {
  dotfiles.features.base.catppuccin = {
    homeManager = ./home-manager.nix;
    nixos = ./nixos.nix;

    # Each channel's Home Manager and NixOS releases need the catppuccin
    # release that is built against them.
    includes = [
      (when isStable [
        {
          homeManager = {inputs, ...}: {imports = [inputs.catppuccin-stable.homeModules.catppuccin];};
          nixos = {inputs, ...}: {imports = [inputs.catppuccin-stable.nixosModules.catppuccin];};
        }
      ])
      (when isUnstable [
        {
          homeManager = {inputs, ...}: {imports = [inputs.catppuccin.homeModules.catppuccin common.autoEnableDefaults];};
          nixos = {inputs, ...}: {imports = [inputs.catppuccin.nixosModules.catppuccin common.autoEnableDefaults];};
        }
      ])
    ];
  };
}
