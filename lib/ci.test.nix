let
  inherit (import ./ci.nix) policyOf;
  rejected = check: !(builtins.tryEval (builtins.deepSeq (policyOf check) true)).success;
in
  assert policyOf {}
  == {
    runOnce = false;
    cohort = "default";
  };
  assert policyOf {
    ci = {
      runOnce = true;
      cohort = "deployment";
    };
  }
  == {
    runOnce = true;
    cohort = "deployment";
  };
  assert rejected {ci.public = false;};
  assert rejected {ci.cohort = "deploy";}; true
