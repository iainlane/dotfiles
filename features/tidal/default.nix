{
  config,
  featureResolver,
  ...
}: let
  inherit (config.dotfiles) features;
in {
  dotfiles.features.tidal = {
    homeManager = {pkgs, ...}: {
      home.packages = [
        (pkgs.callPackage ./ghc.nix {})
        (pkgs.callPackage ./superdirt.nix {})
      ];
    };

    darwin.homebrew.casks = ["supercollider"];

    includes = [
      (featureResolver.when features.base.neovim [features.tidal.neovim])
    ];

    neovim.homeManager = ./neovim.nix;
  };
}
