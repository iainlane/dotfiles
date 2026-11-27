{
  lib,
  pkgs,
  ...
}: let
  paths = {
    rustel = lib.getExe pkgs.rustel;
    rustelNvim = pkgs.rustel-neovim;
  };
  toLua = lib.generators.toLua {};
in {
  dotfiles.neovim.lazyPluginSpecs.rustel = ''
    return dofile(${toLua ./neovim.lua})(${toLua paths})
  '';
}
