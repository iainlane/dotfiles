{
  pkgs,
  lib,
  ...
}: let
  hosts = {
    linux = {
      hostname = "linux.example";
      system = "x86_64-linux";
    };
    darwin = {
      hostname = "darwin.example";
      system = "aarch64-darwin";
    };
  };
  homesWith = standalone: {
    linux = {inherit standalone;};
    darwin = {};
  };
  hostResultsWith = homes:
    lib.mapAttrs (name: _host: {
      configuration = {};
      systemProfile = _: _: {path = pkgs.hello;};
      home = homes.${name};
      deployment.sshOpts = ["-p" "2222"];
    })
    hosts;
  hostResults = hostResultsWith (homesWith {activationPackage = pkgs.hello;});
  fakeCheck = nodes: {
    type = "derivation";
    outputs = ["out"];
    outPath = "/nix/store/00000000000000000000000000000000-fixture";
    drvPath = "/nix/store/00000000000000000000000000000000-fixture.drv";
    name = builtins.unsafeDiscardStringContext (builtins.toJSON {
      names = lib.attrNames nodes;
      paths = lib.mapAttrs (_: node: lib.mapAttrs (_: profile: toString profile.path) node.profiles) nodes;
      contexts = lib.mapAttrs (_: node: lib.mapAttrs (_: profile: builtins.getContext "${profile.path}") node.profiles) nodes;
    });
  };
  deployLibFor = _: {
    activate.home-manager = home: home.activationPackage;
    deployChecks = {nodes}: {
      deploy-schema = fakeCheck nodes;
      deploy-activate = fakeCheck nodes;
    };
  };
  subject = import ./outputs.nix {
    inherit lib hosts hostResults deployLibFor;
    username = "fixture";
  };
  lazySubject = import ./outputs.nix {
    inherit lib hosts deployLibFor;
    hostResults = hostResultsWith (homesWith (throw "Listing the deploy profiles forced a standalone home."));
    username = "fixture";
  };
  checks = system: subject.checks {inherit system;};
  undeployed = import ./outputs.nix {
    inherit lib deployLibFor;
    hosts = {};
    hostResults = {};
    username = "fixture";
  };
  schema = builtins.fromJSON (checks "aarch64-darwin").deploy-schema.name;
  native = system: builtins.fromJSON (checks system).deploy-activate.name;
  paths = {
    linux = {
      fixture = toString pkgs.hello;
      system = toString pkgs.hello;
    };
    darwin.system = toString pkgs.hello;
  };
  contexts = {
    linux = {
      fixture = builtins.getContext "${pkgs.hello}";
      system = builtins.getContext "${pkgs.hello}";
    };
    darwin.system = builtins.getContext "${pkgs.hello}";
  };
  inherit (import ../../lib/ci.nix) policyOf;
  checkPolicy = system: {
    schema = {
      ci = policyOf (checks system).deploy-schema;
      inherit ((checks system).deploy-schema) requiredSystemFeatures;
    };
    activate = {
      ci = policyOf (checks system).deploy-activate;
      inherit ((checks system).deploy-activate) requiredSystemFeatures;
    };
  };
  actual = {
    nodes = subject.deploy.nodes;
    profileNames = lib.mapAttrs (_: node: lib.attrNames node.profiles) lazySubject.deploy.nodes;
    inherit schema;
    nativeLinux = native "x86_64-linux";
    nativeDarwin = native "aarch64-darwin";
    policy = lib.genAttrs ["aarch64-darwin" "x86_64-linux"] checkPolicy;
    checkNames = {
      withoutHosts = lib.attrNames (checks "aarch64-linux");
      withoutNodes = lib.attrNames (undeployed.checks {system = "x86_64-linux";});
    };
  };
  expected = {
    profileNames = {
      linux = ["fixture" "system"];
      darwin = ["system"];
    };
    nodes = {
      linux = {
        inherit (hosts.linux) hostname;
        sshUser = "fixture";
        sshOpts = ["-p" "2222"];
        profilesOrder = ["system" "fixture"];
        profiles = {
          system.path = pkgs.hello;
          fixture = {
            user = "fixture";
            path = pkgs.hello;
          };
        };
      };
      darwin = {
        inherit (hosts.darwin) hostname;
        sshUser = "fixture";
        sshOpts = ["-p" "2222"];
        profilesOrder = ["system"];
        profiles.system.path = pkgs.hello;
      };
    };
    schema = {
      names = ["darwin" "linux"];
      inherit paths;
      contexts = lib.mapAttrs (_: lib.mapAttrs (_: _: {})) paths;
    };
    nativeLinux = {
      names = ["linux"];
      paths = {inherit (paths) linux;};
      contexts = {inherit (contexts) linux;};
    };
    nativeDarwin = {
      names = ["darwin"];
      paths = {inherit (paths) darwin;};
      contexts = {inherit (contexts) darwin;};
    };
    policy = lib.genAttrs ["aarch64-darwin" "x86_64-linux"] (_: {
      schema = {
        ci = {
          runOnce = true;
          public = false;
          cohort = "default";
        };
        requiredSystemFeatures = [];
      };
      activate = {
        ci = {
          runOnce = false;
          public = false;
          cohort = "deployment";
        };
        requiredSystemFeatures = [];
      };
    });
    checkNames = {
      withoutHosts = ["deploy-schema"];
      withoutNodes = [];
    };
  };
in {
  deployment-contracts = assert lib.assertMsg (actual == expected) "Deployment profiles or check policy differ from the expected configuration.";
    pkgs.runCommandLocal "deployment-contracts" {} "touch $out";
}
