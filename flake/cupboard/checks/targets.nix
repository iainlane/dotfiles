{
  hosts,
  nodes,
  homeConfigurations,
  username,
  checks,
  slowChecks,
  targets,
  lib,
  featureResolver,
  ...
}: let
  inherit (import ../../../lib/ci.nix) policyOf validationSystem;
  nixbuild = import ../../../lib/nixbuild.nix {inherit lib;};
  operatingSystems = import ../../../lib/operating-systems.nix;

  buildable = system: check:
    featureResolver.isDarwin (featureResolver.contextForSystem system) || nixbuild.canBuild system check;

  entry = attr: system: rootSuffix: cohort:
    lib.nameValuePair attr {inherit system rootSuffix cohort;};

  deploymentCohort = system: os: "${system}-deploy-${os}";

  profiles = lib.concatLists (lib.mapAttrsToList (hostname: host: let
      os = operatingSystems.${host.os};
      deployed = nodes ? ${hostname};
      cohort = deploymentCohort host.system host.os;
      systemAttr =
        if deployed
        then ".#deploy.nodes.${hostname}.profiles.system.path"
        else ".#${os.outputName}.${hostname}.${lib.concatStringsSep "." os.toplevelPath}";
      homeAttr =
        if deployed
        then ".#deploy.nodes.${hostname}.profiles.${username}.path"
        else ".#homeConfigurations.\"${username}@${hostname}\".activationPackage";
    in
      [(entry systemAttr host.system "${host.system}/${host.os}-${hostname}" cohort)]
      ++ lib.optional (homeConfigurations ? "${username}@${hostname}")
      (entry homeAttr host.system "${host.system}/home-${hostname}" cohort))
    hosts);

  toolCohort = system: let
    native = lib.filterAttrs (_: host: host.system == system) hosts;
    deployed = lib.filterAttrs (hostname: _: nodes ? ${hostname}) native;
    candidates =
      if deployed != {}
      then deployed
      else native;
  in
    deploymentCohort system (lib.head (lib.sort builtins.lessThan (map (host: host.os) (lib.attrValues candidates))));

  deployTools =
    map
    (system: entry ".#packages.${system}.deploy-rs" system "${system}/deploy-rs" (toolCohort system))
    (lib.unique (map (host: host.system) (lib.attrValues hosts)));

  validationEntry = attr: suffix:
    entry attr validationSystem "${validationSystem}/${suffix}" validationSystem;

  selectedChecks = lib.mapAttrs (system: lib.filterAttrs (_: check: buildable system check && (!(policyOf check).runOnce || system == validationSystem))) checks;

  checkCohort = system: check: let
    policy = policyOf check;
  in
    if policy.cohort == "deployment"
    then deploymentCohort system hosts.${policy.host}.os
    else system;

  checkEntries = lib.concatLists (lib.mapAttrsToList
    (system: systemChecks:
      lib.mapAttrsToList
      (name: check: entry ".#checks.${system}.${name}" system "${system}/checks-${name}" (checkCohort system check))
      systemChecks)
    selectedChecks);

  slowCheckEntries =
    map
    (name: validationEntry ".#legacyPackages.${validationSystem}.slowChecks.${name}" "slow-checks-${name}")
    (lib.attrNames (lib.filterAttrs (_: buildable validationSystem) slowChecks));

  required = lib.listToAttrs (
    profiles
    ++ deployTools
    ++ [(validationEntry ".#packages.${validationSystem}.local-packages" "packages")]
    ++ checkEntries
    ++ slowCheckEntries
  );

  expected = {
    coverage = lib.attrNames required;
    policy =
      lib.mapAttrs (_: target: {
        inherit (target) system rootSuffix cohort;
        os =
          if featureResolver.isDarwin (featureResolver.contextForSystem target.system)
          then "macos-latest"
          else if featureResolver.isAarch64 (featureResolver.contextForSystem target.system)
          then "ubuntu-24.04-arm"
          else "ubuntu-latest";
        remote = true;
      })
      required;
  };

  actual = {
    coverage = lib.sort builtins.lessThan (map (target: target.attr) targets);
    policy = lib.listToAttrs (map
      (target: lib.nameValuePair target.attr (removeAttrs target ["attr" "rootDrvPath"]))
      targets);
  };
in
  {pkgs, ...}: {
    checks.cupboard-targets = assert import ../../../lib/ci.test.nix;
      pkgs.runCommandLocal "cupboard-targets" {
        expected = builtins.toJSON expected;
        actual = builtins.toJSON actual;
        nativeBuildInputs = [pkgs.jq];
      }
      ''
        printf '%s' "$expected" >expected.json
        printf '%s' "$actual" >actual.json

        for check in coverage policy; do
          jq --sort-keys ".$check" expected.json >"$check.expected.json"
          jq --sort-keys ".$check" actual.json >"$check.actual.json"

          if ! diff --unified "$check.expected.json" "$check.actual.json"; then
            echo >&2
            echo "The cupboard targets fail the $check check in flake/cupboard/checks/targets.nix." >&2
            echo "Lines marked - are expected and missing; lines marked + are unexpected." >&2
            exit 1
          fi
        done

        touch "$out"
      '';
  }
