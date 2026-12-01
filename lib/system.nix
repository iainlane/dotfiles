# Builds the special arguments shared by the NixOS, nix-darwin and
# system-manager adapters, so a module written for one class finds the same
# arguments under the others.
#
# `lib/home.nix` builds the Home Manager arguments.
{
  inputs,
  lib,
  featureResolver,
}: let
  inherit (import ./ai/agent-resources.nix {inherit lib featureResolver;}) evalMcpServers;
in {
  mkSystemSpecialArgs = {
    hostConfig,
    hostInventory,
    inventoryViews,
    username,
    channel,
    modelCatalog,
  }: {
    inherit inputs hostConfig hostInventory inventoryViews username modelCatalog;
    secrets = import ./secrets.nix {inherit inputs lib;};
    defaultModels = modelCatalog.defaults;
    pkgs-stable = channel.stable;
    pkgs-unstable = channel.unstable;
    mcpServers =
      (evalMcpServers {
        context = featureResolver.contextForHost hostConfig;
        inherit (hostConfig) name features excludes;
        specialArgs = {
          inherit inputs;
          inherit (hostConfig) system;
          pkgs = channel.primary;
          pkgs-unstable = channel.unstable;
        };
      }).servers;
  };
}
