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
    server = {
      hostname = "server.example";
      system = "x86_64-linux";
    };
    darwin = {
      hostname = "darwin.example";
      system = "aarch64-darwin";
    };
  };
  homesWith = standalone: {
    linux = {inherit standalone;};
    server = {};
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
  systems = ["aarch64-darwin" "x86_64-linux"];
  schema = builtins.fromJSON (checks "aarch64-darwin").deploy-schema.name;
  activation = system:
    lib.mapAttrs (_: check: builtins.fromJSON check.name)
    (lib.filterAttrs (name: _: name != "deploy-schema") (checks system));
  paths = {
    linux = {
      fixture = toString pkgs.hello;
      system = toString pkgs.hello;
    };
    server.system = toString pkgs.hello;
    darwin.system = toString pkgs.hello;
  };
  contexts = lib.mapAttrs (_: lib.mapAttrs (_: _: builtins.getContext "${pkgs.hello}")) paths;
  activationOf = name: {
    names = [name];
    paths = {${name} = paths.${name};};
    contexts = {${name} = contexts.${name};};
  };
  inherit (import ../../lib/ci.nix) policyOf;
  checkPolicy = system:
    lib.mapAttrs (_: check: {
      ci = policyOf check;
      inherit (check) requiredSystemFeatures;
    })
    (checks system);
  actual = {
    nodes = subject.deploy.nodes;
    profileNames = lib.mapAttrs (_: node: lib.attrNames node.profiles) lazySubject.deploy.nodes;
    inherit schema;
    activation = lib.genAttrs systems activation;
    policy = lib.genAttrs systems checkPolicy;
    checkNames = {
      withoutHosts = lib.attrNames (checks "aarch64-linux");
      withoutNodes = lib.attrNames (undeployed.checks {system = "x86_64-linux";});
    };
  };
  node = name: profiles:
    {
      inherit (hosts.${name}) hostname;
      sshUser = "fixture";
      sshOpts = ["-p" "2222"];
    }
    // profiles;
  schemaPolicy = {
    ci = {
      runOnce = true;
      cohort = "default";
      host = null;
    };
    requiredSystemFeatures = [];
  };
  activatePolicy = host: {
    ci = {
      runOnce = false;
      cohort = "deployment";
      inherit host;
    };
    requiredSystemFeatures = [];
  };
  expected = {
    profileNames = {
      linux = ["fixture" "system"];
      server = ["system"];
      darwin = ["system"];
    };
    nodes = {
      linux = node "linux" {
        profilesOrder = ["system" "fixture"];
        profiles = {
          system.path = pkgs.hello;
          fixture = {
            user = "fixture";
            path = pkgs.hello;
          };
        };
      };
      server = node "server" {
        profilesOrder = ["system"];
        profiles.system.path = pkgs.hello;
      };
      darwin = node "darwin" {
        profilesOrder = ["system"];
        profiles.system.path = pkgs.hello;
      };
    };
    schema = {
      names = ["darwin" "linux" "server"];
      inherit paths;
      contexts = lib.mapAttrs (_: lib.mapAttrs (_: _: {})) paths;
    };
    activation = {
      aarch64-darwin.deploy-activate-darwin = activationOf "darwin";
      x86_64-linux = {
        deploy-activate-linux = activationOf "linux";
        deploy-activate-server = activationOf "server";
      };
    };
    policy = {
      aarch64-darwin = {
        deploy-schema = schemaPolicy;
        deploy-activate-darwin = activatePolicy "darwin";
      };
      x86_64-linux = {
        deploy-schema = schemaPolicy;
        deploy-activate-linux = activatePolicy "linux";
        deploy-activate-server = activatePolicy "server";
      };
    };
    checkNames = {
      withoutHosts = ["deploy-schema"];
      withoutNodes = [];
    };
  };
in {
  deployment-contracts = assert lib.assertMsg (actual == expected) "Deployment profiles or check policy differ from the expected configuration.";
    pkgs.runCommandLocal "deployment-contracts" {} "touch $out";
}
