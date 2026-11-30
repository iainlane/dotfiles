# Host outputs, deployment tools and checks whose CI policy has the
# `deployment` cohort share a cohort for each system. Other packages and
# checks use a separate cohort. A host with the `deploy-rs` feature is
# published as its deploy-rs profiles, and any other host as its system and
# home outputs. `lib/ci.nix` defines the policy.
#
# Public targets omit host outputs and the checks that are not public, which
# are the checks that read the private secrets input. Fork pull requests and
# merge groups build this subset without publishing.
#
# Linux targets build on nixbuild.net. Darwin runners also enable those
# builders for Linux guest dependencies. A check is left out on a Linux system
# when it requires a system feature, such as `kvm`, that nixbuild.net does not
# support on that system.
{
  config,
  lib,
  featureResolver,
  ...
}: let
  inherit (config.dotfiles) username;
  inherit (config.flake) deploy;
  inherit (config.dotfiles) hosts;
  inherit (import ../../lib/ci.nix) policyOf validationSystem;
  operatingSystems = import ../../lib/operating-systems.nix;
  nixbuild = import ../../lib/nixbuild.nix {inherit lib;};

  baseFor = system: let
    platform = featureResolver.contextForSystem system;
  in {
    inherit system;
    bestEffort = false;
    cohort = system;
    os =
      if featureResolver.isDarwin platform
      then "macos-latest"
      else if featureResolver.isAarch64 platform
      then "ubuntu-24.04-arm"
      else "ubuntu-latest";
    remote = true;
  };

  deploymentFor = system:
    baseFor system
    // {cohort = "${system}-deploy";};

  homeName = name: "${username}@${name}";

  systemTarget = name: host: let
    os = operatingSystems.${host.os};
  in
    if deploy.nodes ? ${name}
    then {
      attr = ".#deploy.nodes.${name}.profiles.system.path";
      rootDrvPath = deploy.nodes.${name}.profiles.system.path.drvPath;
    }
    else {
      attr = ".#${os.outputName}.${name}.${lib.concatStringsSep "." os.toplevelPath}";
      rootDrvPath = (lib.getAttrFromPath os.toplevelPath config.flake.${os.outputName}.${name}).drvPath;
    };

  homeTarget = name:
    if deploy.nodes ? ${name}
    then {
      attr = ".#deploy.nodes.${name}.profiles.${username}.path";
      rootDrvPath = deploy.nodes.${name}.profiles.${username}.path.drvPath;
    }
    else {
      attr = ".#homeConfigurations.\"${homeName name}\".activationPackage";
      rootDrvPath = config.flake.homeConfigurations.${homeName name}.activationPackage.drvPath;
    };

  systemEntry = name: host:
    deploymentFor host.system
    // systemTarget name host
    // {rootSuffix = "${host.system}/${host.os}-${name}";};

  homeEntry = name: host:
    deploymentFor host.system
    // homeTarget name
    // {rootSuffix = "${host.system}/home-${name}";};

  profileEntries =
    lib.mapAttrsToList systemEntry hosts
    ++ lib.mapAttrsToList homeEntry (lib.filterAttrs (name: _: config.flake.homeConfigurations ? ${homeName name}) hosts);

  deployToolEntries =
    map
    (system:
      deploymentFor system
      // {
        attr = ".#packages.${system}.deploy-rs";
        rootDrvPath = config.flake.packages.${system}.deploy-rs.drvPath;
        rootSuffix = "${system}/deploy-rs";
      })
    (lib.sort builtins.lessThan (lib.unique (map (host: host.system) (lib.attrValues hosts))));

  outputEntry = system: attr: suffix: package:
    baseFor system
    // {
      inherit attr;
      rootDrvPath = package.drvPath;
      rootSuffix = "${system}/${suffix}";
    };

  validationEntry = outputEntry validationSystem;

  packageEntry =
    validationEntry
    ".#packages.${validationSystem}.local-packages"
    "packages"
    config.flake.packages.${validationSystem}.local-packages;

  buildable = system: check:
    featureResolver.isDarwin (featureResolver.contextForSystem system) || nixbuild.canBuild system check;

  checkEntriesFor = system: systemChecks:
    lib.mapAttrsToList
    (name: check:
      outputEntry system ".#checks.${system}.${name}" "checks-${name}" check
      // lib.optionalAttrs ((policyOf check).cohort == "deployment") {
        inherit (deploymentFor system) cohort;
      })
    (lib.filterAttrs (_: check: buildable system check && (!(policyOf check).runOnce || system == validationSystem)) systemChecks);

  checks = config.flake.checks;
  checkEntries = lib.concatLists (lib.mapAttrsToList checkEntriesFor checks);

  # Filter on the policy before `checkEntriesFor` reads anything else, so
  # a private check's derivation is never evaluated.
  publicCheckEntries = lib.concatLists (lib.mapAttrsToList
    (system: systemChecks: checkEntriesFor system (lib.filterAttrs (_: check: (policyOf check).public) systemChecks))
    checks);

  slowCheckEntries =
    lib.mapAttrsToList
    (name:
      validationEntry
      ".#legacyPackages.${validationSystem}.slowChecks.${name}"
      "slow-checks-${name}")
    (lib.filterAttrs (_: buildable validationSystem) config.flake.legacyPackages.${validationSystem}.slowChecks);
in {
  flake = {
    cupboardOutputs = profileEntries ++ deployToolEntries ++ [packageEntry] ++ checkEntries ++ slowCheckEntries;
    cupboardPublicOutputs = [packageEntry] ++ publicCheckEntries ++ slowCheckEntries;
  };
}
