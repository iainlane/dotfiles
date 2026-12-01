# The installers as systems that NixOS hosts consume. Each NixOS host gets an
# instance of each, built for the host's system and channel and named after
# the host.
{
  lib,
  featureResolver,
  features,
}: let
  installer = feature: {
    os = "nixos";
    usedBy = featureResolver.isNixos;
    parameters.hostname = lib.mkOption {
      type = lib.types.str;
      description = "The installer's network name.";
    };
    parametersFor = consumer: {
      inherit (consumer) system channel;
      hostname = "${consumer.name}-installer";
    };
    features = [feature];
  };
in {
  netboot-installer = installer features.installer.netboot;
  iso-installer = installer features.installer.iso;
}
