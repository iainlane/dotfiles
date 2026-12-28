{
  cfg,
  imagePath,
  lib,
  pkgs,
  quadlet,
  units,
}: let
  imageName = "unifi-os";
  network = units.networks.unifinet.ref;

  volumes = import ./volumes.nix;

  uuidBuilder = pkgs.writeShellApplication {
    name = "unifi-build-uuid-env";
    runtimeInputs = with pkgs; [coreutils util-linux gnugrep];
    text = builtins.readFile ./build-uuid-env.bash;
  };

  migration = pkgs.writeShellApplication {
    name = "unifi-migrate60";
    runtimeInputs = [(units.podmanPackage or pkgs.podman)];
    text = builtins.readFile ./migrate60.bash;
  };

  unifiContainer = import ./container.nix {
    inherit cfg network quadlet volumes;
    inherit (imagePath) firmwarePlatform;
    serverVersion = imagePath.version;
    image = units.images.${imageName}.ref;
    uuidBuilder = "${uuidBuilder}/bin/unifi-build-uuid-env";
  };
in {
  networks.unifinet = {};

  volumes = lib.genAttrs (map (mount: mount.volume) volumes) (_: {});

  images.${imageName}.imageConfig = {
    image = "docker-archive:${imagePath}/image.tar";
    tag = "localhost/${imagePath.imageTag}";
  };

  containers.unifi-os = lib.recursiveUpdate unifiContainer {
    serviceConfig.ExecStartPre =
      unifiContainer.serviceConfig.ExecStartPre
      ++ ["${lib.getExe migration} ${imagePath} localhost/${imagePath.imageTag}"];
    containerConfig.healthStartupCmd = "test -f /persistent/.migrated60 && " + unifiContainer.containerConfig.healthStartupCmd;
  };
}
