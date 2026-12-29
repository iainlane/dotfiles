{
  lib,
  pkgs,
  ...
}: {
  dotfiles.neovim.plugins.rustel = {
    package = pkgs.rustel-neovim;
    spec = ./neovim.lua;
    args.rustel = lib.getExe pkgs.rustel;
  };
}
