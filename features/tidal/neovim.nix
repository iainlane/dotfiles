{pkgs, ...}: let
  treesitter = pkgs.vimPlugins.nvim-treesitter;
  superdirt = pkgs.callPackage ./superdirt.nix {};
  tidalGhc = pkgs.callPackage ./ghc.nix {};
in {
  dotfiles.neovim.plugins.tidal = {
    package = pkgs.tidal-nvim;
    spec = ./neovim.lua;
    args = {
      haskellParser = treesitter.parsers.haskell;
      haskellQueries = treesitter.queries.haskell;
      ghci = "${tidalGhc}/bin/ghci";
      superdirt = "${superdirt}/bin/tidal-superdirt";
    };
  };
}
