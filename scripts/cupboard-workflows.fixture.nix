{
  lib,
  systems,
  inputs,
}: let
  inherit (import ../lib/ci.nix) validationSystem;
  fakePackage = name: {
    drvPath = "/nix/store/00000000000000000000000000000000-${name}.drv";
  };
  fixtureConfig.dotfiles = {
    username = "tester";
    hosts = {
      test = {
        system = "x86_64-linux";
        os = "nixos";
      };
      mac = {
        system = "aarch64-darwin";
        os = "darwin";
      };
    };
  };
  fixtureConfig.flake = {
    deploy.nodes = {
      test.profiles = {
        system.path = fakePackage "system-test";
        tester.path = fakePackage "home-test";
      };
      mac.profiles.system.path = fakePackage "system-mac";
    };
    homeConfigurations."tester@test".activationPackage = fakePackage "home-test";
    packages = {
      aarch64-darwin.deploy-rs = fakePackage "deploy-rs-darwin";
      x86_64-linux = {
        deploy-rs = fakePackage "deploy-rs-linux";
        local-packages = fakePackage "packages";
      };
    };
    legacyPackages = lib.genAttrs systems (system: {
      slowChecks.example-slow = fakePackage "slow-${system}";
    });
    checks = lib.genAttrs systems (system:
      {
        deploy-activate =
          fakePackage "activate"
          // {
            ci = {
              public = false;
              cohort = "deployment";
            };
          };
        deploy-schema =
          fakePackage "deploy"
          // {
            ci = {
              runOnce = true;
              public = false;
            };
          };
        example = fakePackage "example";
        global = fakePackage "global" // {ci.runOnce = true;};
        falcon-kernel-test = fakePackage "falcon" // {ci.public = false;};
        host-evaluation-home-test = fakePackage "host" // {ci.public = false;};
        prompt-conformance-configuration = fakePackage "configuration";
      }
      // lib.optionalAttrs (lib.hasSuffix "-linux" system) {
        kvm-build = fakePackage "kvm" // {requiredSystemFeatures = ["kvm"];};
        vm-test =
          fakePackage "vm"
          // {
            config.requiredFeatures = {
              apple-virt = false;
              kvm = true;
              nixos-test = true;
            };
          };
      });
  };
  subject = config:
    import ../flake/cupboard/targets.nix {
      inherit lib config;
      featureResolver = import ../lib/features.nix {inherit lib;};
    };
  complete = subject fixtureConfig;
  publicOnly = subject {
    inherit (fixtureConfig) dotfiles;
    flake =
      fixtureConfig.flake
      // {
        deploy = throw "Private deploy profiles were evaluated.";
        # A private check's policy is readable, and every other attribute
        # fails when it is evaluated.
        checks = lib.mapAttrs (_: checks:
          lib.mapAttrs (name: check:
            if (check.ci.public or true)
            then check
            else
              lib.mapAttrs (attribute: value:
                if attribute == "ci"
                then value
                else throw "The private check ${name} was evaluated.")
              check)
          checks)
        fixtureConfig.flake.checks;
      };
  };
  lazyChecksFor = system: let
    runCommandLocal = name: _: _:
      fakePackage name
      // {
        type = "derivation";
        outputs = ["out"];
      };
    mkAssertionCheck = import ../lib/assertion-check.nix {
      inherit lib;
      pkgs = {inherit runCommandLocal;};
    };
    assertionChecks = {
      assertion-pass = mkAssertionCheck {
        name = "assertion-pass";
        assertions = [
          {
            assertion = true;
            message = throw "A passing assertion forced its message.";
          }
        ];
      };
      assertion-fail = mkAssertionCheck {
        name = "assertion-fail";
        assertions = [
          {
            assertion = true;
            message = "The first assertion passes.";
          }
          {
            assertion = false;
            message = "The second assertion fails.";
          }
        ];
      };
      assertion-unavailable = mkAssertionCheck {
        name = "assertion-unavailable";
        assertions = throw "Scheduling forced the assertion inputs.";
      };
    };
    config.dotfiles = {
      username = "tester";
      hosts.fixture = {
        inherit system;
        os =
          if lib.hasSuffix "-darwin" system
          then "darwin"
          else "nixos";
        hostname = "fixture";
      };
    };
    hostResults = throw "The host configuration was forced.";
    hostChecks =
      (import ../flake/host-assembly/checks/evaluation.nix {
        inherit lib hostResults;
        hostMetadata = throw "Public scheduling forced host metadata.";
        inherit (config.dotfiles) hosts username;
      }) {
        inherit system;
        pkgs = {inherit runCommandLocal;};
      };
    deployChecks = (import ../features/deploy-rs/checks.nix {
      inherit lib;
      deployLibFor = _: {
        deployChecks = {nodes}: builtins.deepSeq nodes {};
      };
      hosts = config.dotfiles.hosts;
      nodes = throw "The deploy nodes were forced.";
    }) {inherit system;};
    managedChecks =
      import ../features/hermes/managed-config-host-check.nix {
        hostConfig.name = "fixture";
        systemConfig = hostResults;
      } {
        inherit lib;
        pkgs = {inherit runCommandLocal;};
      };
    librechatChecks =
      (import ../features/inference/librechat/home-manager-check.nix {
        features.inference.librechat = {};
        featureResolver = {};
        modelCatalog = {};
        guestDefinition = {};
      }) {
        inherit lib system;
        buildSystem = _: _: throw "Scheduling built the LibreChat guest.";
        pkgs-stable = {};
        flakeContext = {};
        flakeContexts = lib.genAttrs systems (_: {});
        inputs =
          inputs
          // {
            home-manager.lib.homeManagerConfiguration = _: throw "Scheduling forced the LibreChat Home Manager fixture.";
          };
        pkgs = {
          inherit runCommandLocal;
          stdenv.hostPlatform.isDarwin = lib.hasSuffix "-darwin" system;
        };
      };
  in
    assertionChecks
    // hostChecks
    // deployChecks
    // managedChecks
    // lib.getAttrs ["librechat-home-manager" "librechat-bundle-exclusion"] librechatChecks;
  lazyVm = lib.lazyDerivation {
    derivation = throw "The VM test derivation was forced.";
    passthru.config.requiredFeatures = {
      apple-virt = false;
      kvm = true;
      nixos-test = true;
    };
  };
  lazyChecks = lib.genAttrs systems (system:
    lazyChecksFor system
    // lib.optionalAttrs (lib.hasSuffix "-linux" system) {vm-test = lazyVm;});
  lazyTargets =
    (subject {
      inherit (fixtureConfig) dotfiles;
      flake =
        fixtureConfig.flake
        // {
          checks = lazyChecks;
          legacyPackages.${validationSystem}.slowChecks.vm-test = lazyVm;
        };
    }).flake.cupboardOutputs;
  nixbuild = import ../lib/nixbuild.nix {inherit lib;};
in {
  inherit validationSystem;
  checkSystems = lib.attrNames fixtureConfig.flake.checks;
  outputs = complete.flake.cupboardOutputs;
  publicOutputs = complete.flake.cupboardPublicOutputs or [];
  publicOutputsWithoutSecrets = publicOnly.flake.cupboardPublicOutputs or [];
  lazyScheduling = {
    count = builtins.length lazyTargets;
    selected = map (target: target.attr) lazyTargets;
    checks = lib.mapAttrs (_:
      lib.mapAttrs (_: check: {
        isDerivation = lib.isDerivation check;
        runOnce = check.ci.runOnce or false;
        requiredFeatures = nixbuild.requiredFeatures check;
        drvPathFails = !(builtins.tryEval check.drvPath).success;
      }))
    lazyChecks;
  };
}
