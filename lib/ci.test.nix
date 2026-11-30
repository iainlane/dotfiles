let
  inherit (import ./ci.nix) policyOf;
  rejected = check: !(builtins.tryEval (builtins.deepSeq (policyOf check) true)).success;
in
  assert policyOf {}
  == {
    runOnce = false;
    public = true;
    cohort = "default";
  };
  assert policyOf {
    ci = {
      public = false;
      cohort = "deployment";
    };
  }
  == {
    runOnce = false;
    public = false;
    cohort = "deployment";
  };
  assert rejected {ci.publik = false;};
  assert rejected {ci.cohort = "deploy";}; true
