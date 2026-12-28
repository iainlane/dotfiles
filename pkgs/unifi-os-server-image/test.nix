{
  lib,
  pkgs,
  callPackage,
  quadletNix,
  unifi-os-server-image,
}: let
  integration = callPackage ../../lib/integration.nix {};
  port = 11443;
  deployment = import (pkgs.path + "/nixos/lib/eval-config.nix") {
    inherit pkgs;
    system = pkgs.stdenv.hostPlatform.system;
    modules = [
      "${quadletNix}/nixos-module.nix"
      ({config, ...}: {
        system.stateVersion = lib.trivial.release;
        virtualisation.quadlet = import ../../features/unifi/quadlet.nix {
          inherit lib pkgs;
          cfg = {
            listenAddress = "127.0.0.1";
            webPort = port;
            extraPorts = [];
          };
          imagePath = unifi-os-server-image;
          quadlet = import ../../lib/quadlet.nix {inherit lib;};
          units = config.virtualisation.quadlet;
        };
      })
    ];
  };
  files = lib.filterAttrs (path: _: lib.hasPrefix "containers/systemd/" path) deployment.config.environment.etc;
  units = pkgs.linkFarm "unifi-test-units" (lib.mapAttrsToList (path: file: {
      name = baseNameOf path;
      path = file.source;
    })
    files);
  # UniFi ships MongoDB 3.6. Newer drivers reject its wire protocol.
  python = pkgs.python313.withPackages (ps: [
    (ps.buildPythonPackage rec {
      pname = "pymongo";
      version = "4.10.1";
      pyproject = true;
      src = pkgs.fetchPypi {
        inherit pname version;
        hash = "sha256-qd4CvlO2u5jv4LntqE/6HsAn/LI6LeYsT5Qdmi8vMzA=";
      };
      build-system = [ps.hatchling ps.hatch-requirements-txt ps.setuptools];
      dependencies = [ps.dnspython];
      pythonImportsCheck = ["pymongo"];
    })
  ]);
  probe = pkgs.writeShellScript "unifi-probe" ''
    set -eu
    pid=$(podman inspect --format '{{.State.Pid}}' unifi-os)
    exec ${pkgs.util-linux}/bin/nsenter -t "$pid" -n ${python}/bin/python3 ${./probe.py} "$@"
  '';
  start = ''
    from datetime import timedelta
    machine.succeed("systemctl start unifi-os.service", timeout=timedelta(minutes=20))
    machine.wait_until_succeeds("curl -kfSs https://127.0.0.1:${toString port}/api/ping", timeout=timedelta(minutes=1))
  '';
  stop = ''machine.succeed("systemctl stop unifi-os.service", "systemctl show unifi-os.service -p Result --value | grep -x success")'';
  scenario = {
    inherit (unifi-os-server-image) version;
    install =
      ''
        if machine.execute("systemctl is-active --quiet unifi-os.service")[0] == 0:
            ${stop}
            machine.succeed("systemctl stop unifi-os-image.service")
        machine.succeed("mkdir -p /run/containers/systemd")
        machine.succeed("cp -Lf ${units}/* /run/containers/systemd/")
        machine.succeed("systemctl daemon-reload")
      ''
      + start;
    populate = ''
      machine.succeed("${probe} populate")
    '';
    verify = _: ''
      machine.succeed("test $(podman inspect --format '{{.ImageName}}' unifi-os) = localhost/${unifi-os-server-image.imageTag}")
      machine.succeed("${probe} verify")
    '';
    restart = stop + "\n" + start;
  };
  test = previous:
    integration.vm {
      name =
        if previous == null
        then "unifi-clean"
        else "unifi-upgrade";
      inherit scenario previous;
      node = {pkgs, ...}: {
        virtualisation = {
          podman.enable = true;
          memorySize = 6144;
          cores = 2;
          diskSize = 24576;
        };
        environment.systemPackages = [pkgs.curl];
      };
    };
in {
  inherit scenario;
  clean = test null;
  upgradeFrom = test;
}
