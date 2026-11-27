{
  config,
  featureResolver,
  ...
}: let
  inherit (config.dotfiles) features;
in {
  dotfiles.features.rustel = {
    homeManager = {pkgs, ...}: {
      home.packages = [pkgs.rustel];
    };

    includes = [
      (featureResolver.when features.base.neovim [features.rustel.neovim])
    ];

    neovim = {
      homeManager = ./neovim.nix;
      checks = ./neovim-check.nix;
    };
  };
}
