let
  inherit (import ./ci.nix) policyOf;
  rejected = check: !(builtins.tryEval (builtins.deepSeq (policyOf check) true)).success;
in
  assert policyOf {}
  == {
    runOnce = false;
    cohort = "default";
    host = null;
  };
  assert policyOf {
    ci = {
      runOnce = true;
      cohort = "deployment";
      host = "fixture";
    };
  }
  == {
    runOnce = true;
    cohort = "deployment";
    host = "fixture";
  };
  assert rejected {ci.public = false;};
  assert rejected {ci.cohort = "deploy";};
  assert rejected {ci.cohort = "deployment";};
  assert rejected {ci.host = "fixture";}; true
