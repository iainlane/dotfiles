let
  defaults = {
    runOnce = false;
    cohort = "default";
    host = null;
  };

  cohorts = ["default" "deployment"];
in {
  validationSystem = "x86_64-linux";

  # A check's CI policy, from its `passthru.ci`:
  #
  # - `runOnce`: CI builds the check only on `validationSystem`.
  # - `cohort`: `deployment` publishes the check with the host outputs of
  #   `host`, a host on the check's system.
  policyOf = check: let
    policy = defaults // check.ci or {};
    unknown = builtins.filter (field: !(defaults ? ${field})) (builtins.attrNames policy);
  in
    if unknown != []
    then throw "Unknown CI policy fields: ${builtins.concatStringsSep ", " unknown}"
    else if !(builtins.elem policy.cohort cohorts)
    then throw "Unknown CI cohort: ${policy.cohort}"
    else if (policy.cohort == "deployment") != (policy.host != null)
    then throw "A CI policy sets host if and only if its cohort is deployment"
    else policy;
}
