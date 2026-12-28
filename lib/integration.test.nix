{lib}: let
  plan = import ./integration-plan.nix {inherit lib;};
  fixture = version: {
    inherit version;
    install = "install " + version;
    populate = "populate " + version;
    verify = previousVersion:
      "verify "
      + version
      + " from "
      + (
        if previousVersion == null
        then "clean"
        else previousVersion
      );
    restart = "restart " + version;
  };
  old = fixture "1";
  current = fixture "2";
  commands = previous: candidate: map (step: step.script) (plan {inherit previous candidate;});
  baseline = ["install 1" "populate 1" "verify 1 from clean"];
  upgrades = import ./upgrades.nix {inherit lib;};
  package = version: path: let
    integration = {
      scenario = fixture version;
      clean.drvPath = path;
      upgradeFrom = previous: [previous.version version];
    };
  in {
    inherit integration;
    passthru = {inherit integration;};
  };
  base = {
    tool = package "1" "base";
    fixed = package "1" "unchanged";
    cleanOnly.passthru.integration.scenario = {verify = _: "clean";};
  };
  candidate =
    base
    // {
      tool = package "2" "next";
      added = package "1" "new";
    };
  rejects = previous: candidate: !(builtins.tryEval (builtins.deepSeq (commands previous candidate) true)).success;
in
  assert commands null current == ["install 2" "populate 2" "verify 2 from clean" "restart 2" "verify 2 from clean"];
  assert commands old current == baseline ++ ["install 2" "verify 2 from 1" "restart 2" "verify 2 from 1"];
  assert commands old old == baseline ++ ["install 1" "verify 1 from 1" "restart 1" "verify 1 from 1"];
  assert commands null {verify = _: "smoke";} == ["smoke"];
  assert rejects {verify = _: "unpopulated";} current;
  assert upgrades {inherit base candidate;} == {tool = ["1" "2"];};
  assert upgrades {
    inherit base;
    candidate = base // {tool = package "1" "repackaged";};
  }
  == {tool = ["1" "1"];};
  assert upgrades {
    inherit base;
    candidate = base;
    all = true;
  }
  == {
    tool = ["1" "1"];
    fixed = ["1" "1"];
  };
  assert !(builtins.tryEval (builtins.deepSeq (upgrades {
      inherit base;
      candidate = {};
    })
    true)).success; true
