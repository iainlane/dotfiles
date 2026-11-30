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

  entry = attr: system: rootSuffix:
    lib.nameValuePair attr {inherit system rootSuffix;};

  profiles = lib.concatLists (lib.mapAttrsToList (hostname: host: let
    os = operatingSystems.${host.os};
    deployed = nodes ? ${hostname};
    systemAttr =
      if deployed
      then ".#deploy.nodes.${hostname}.profiles.system.path"
      else ".#${os.outputName}.${hostname}.${lib.concatStringsSep "." os.toplevelPath}";
    homeAttr =
      if deployed
      then ".#deploy.nodes.${hostname}.profiles.${username}.path"
      else ".#homeConfigurations.\"${username}@${hostname}\".activationPackage";
  in
    [(entry systemAttr host.system "${host.system}/${host.os}-${hostname}")]
    ++ lib.optional (homeConfigurations ? "${username}@${hostname}")
    (entry homeAttr host.system "${host.system}/home-${hostname}"))
  hosts);

  deployTools =
    map
    (system: entry ".#packages.${system}.deploy-rs" system "${system}/deploy-rs")
    (lib.unique (map (host: host.system) (lib.attrValues hosts)));

  validationEntry = attr: suffix:
    entry attr validationSystem "${validationSystem}/${suffix}";

  selectedChecks = lib.mapAttrs (system: lib.filterAttrs (_: check: buildable system check && (!(policyOf check).runOnce || system == validationSystem))) checks;

  checkEntries = lib.concatLists (lib.mapAttrsToList
    (system: systemChecks:
      map
      (name: entry ".#checks.${system}.${name}" system "${system}/checks-${name}")
      (lib.attrNames systemChecks))
    selectedChecks);

  deploymentChecks = lib.concatLists (lib.mapAttrsToList
    (system: systemChecks:
      map (name: ".#checks.${system}.${name}")
      (lib.attrNames (lib.filterAttrs (_: check: (policyOf check).cohort == "deployment") systemChecks)))
    selectedChecks);

  slowCheckEntries =
    map
    (name: validationEntry ".#legacyPackages.${validationSystem}.slowChecks.${name}" "slow-checks-${name}")
    (lib.attrNames (lib.filterAttrs (_: buildable validationSystem) slowChecks));

  deploymentTargets =
    lib.listToAttrs (profiles ++ deployTools)
    // lib.genAttrs deploymentChecks (_: true);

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
      lib.mapAttrs (attr: target: {
        inherit (target) system rootSuffix;
        bestEffort = false;
        cohort =
          if deploymentTargets ? ${attr}
          then "${target.system}-deploy"
          else target.system;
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
