{config, ...}: let
  inherit (config.dotfiles) features halls;
in {
  dotfiles.hosts.cripps = {
    os = "generic-linux";
    arch = "x86_64";
    hostname = "cripps.orangesquash.org.uk";
    motd = halls.cripps;
    inventoryModule.ssh.destination = {
      enable = true;
      aliases = ["os"];
    };
    features = [features.base features.deploy-rs];
  };
}
