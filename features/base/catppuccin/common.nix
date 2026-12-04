# Helpers shared by the home-manager and NixOS catppuccin modules.
{
  defaults = {lib, ...}: {
    catppuccin = {
      enable = lib.mkDefault true;
      autoEnable = lib.mkDefault false;
      flavor = lib.mkDefault "latte";
    };
  };
}
