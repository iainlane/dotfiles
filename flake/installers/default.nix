{
  config,
  inputs,
  lib,
  featureResolver,
  hostResults,
  systemsFor,
  withSystem,
  ...
}: let
  nixosHosts = lib.filterAttrs (_: host: featureResolver.isNixos (featureResolver.contextForHost host)) config.dotfiles.hosts;

  outputs = import ./outputs.nix {
    inherit inputs lib featureResolver withSystem nixosHosts;
    hostToplevels = lib.mapAttrs (_: result: result.toplevel) hostResults;
    installersFor =
      lib.mapAttrs (hostname: _: {
        netboot = systemsFor.${hostname}.netboot-installer;
        iso = systemsFor.${hostname}.iso-installer;
      })
      nixosHosts;
  };
in {
  dotfiles.systems = import ./systems.nix {
    inherit lib featureResolver;
    inherit (config.dotfiles) features;
  };

  perSystem = {
    pkgs,
    pkgs-stable,
    system,
    ...
  }: let
    args = {inherit pkgs pkgs-stable system;};
  in {
    packages = outputs.packages args;
    apps = outputs.apps args;
    checks = import ../../lib/netboot/check.nix {inherit featureResolver lib;} args;
  };
}
