{
  lib,
  pkgs,
  ...
}: let
  toLua = lib.generators.toLua {};
  treesitter = pkgs.vimPlugins.nvim-treesitter;
  superdirt = pkgs.callPackage ./superdirt.nix {};
  tidalGhc = pkgs.callPackage ./ghc.nix {};
  paths = {
    tidalNvim = pkgs.tidal-nvim;
    haskellParser = treesitter.parsers.haskell;
    haskellQueries = treesitter.queries.haskell;
    ghci = "${tidalGhc}/bin/ghci";
    superdirt = "${superdirt}/bin/tidal-superdirt";
  };
in {
  dotfiles.neovim.lazyPluginSpecs.tidal = ''
    return dofile(${toLua ./neovim.lua})(${toLua paths})
  '';
}
