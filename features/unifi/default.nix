# The UniFi OS controller.
#
# Ubiquiti publish UniFi OS Server as a firmware installer with an embedded
# OCI archive. Extract the archive at build time and load it from the store.
{config, ...}: let
  inherit (config.dotfiles) features;
in {
  imports = [./backup];

  dotfiles.flakeSystem.includes = [features.unifi];

  dotfiles.features.unifi = {
    checks = [./checks.nix];

    includes = [
      features.containers
      # The controller's ports are published on the host's LAN address, which
      # the network feature derives.
      features.network
      features.unifi.backup
    ];

    systemManager = {
      config,
      lib,
      pkgs,
      quadlet,
      ...
    }: let
      cfg = config.dotfiles.unifi;
    in {
      imports = [./options.nix];

      config = {
        virtualisation.quadlet = import ./quadlet.nix {
          inherit cfg lib pkgs quadlet;
          imagePath = pkgs.unifi-os-server-image;
          units = config.virtualisation.quadlet;
        };
      };
    };
  };
}
