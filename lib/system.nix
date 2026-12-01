# Builds the special arguments shared by the NixOS, nix-darwin and
# system-manager adapters, so a module written for one class finds the same
# arguments under the others.
#
# `lib/home.nix` builds the Home Manager arguments.
{inputs}: {
  mkSystemSpecialArgs = {
    hostConfig,
    hostInventory,
    inventoryViews,
    username,
    channel,
    modelCatalog,
  }: {
    inherit inputs hostConfig hostInventory inventoryViews username modelCatalog;
    defaultModels = modelCatalog.defaults;
    pkgs-stable = channel.stable;
    pkgs-unstable = channel.unstable;
  };
}
