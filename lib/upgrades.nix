{lib}: {
  base,
  candidate,
  all ? false,
}: let
  optedIn = lib.filterAttrs (_: package: package ? passthru.integration.scenario.populate);
  before = optedIn base;
  after = optedIn candidate;
  select = name: old:
    if !(builtins.hasAttr name after)
    then throw "Upgrade test for ${name} disappeared from the candidate"
    else all || old.integration.clean.drvPath != after.${name}.integration.clean.drvPath;
in
  lib.mapAttrs
  (name: old: after.${name}.integration.upgradeFrom old.integration.scenario)
  (lib.filterAttrs select before)
