system: outputs: let
  targets = kind: attrs:
    map (name: let
      value = attrs.${name};
      useAggregate = kind == "packages" && value ? passthru.ci.aggregatePackage;
      target =
        if useAggregate
        then value.passthru.ci.aggregatePackage
        else value;
      suffix =
        if useAggregate
        then ".passthru.ci.aggregatePackage"
        else "";
    in {
      name = "${kind}.${system}.${builtins.toJSON name}${suffix}";
      value = target.drvPath;
    }) (builtins.attrNames attrs);

  # The preceding treefmt hook runs both tools on staged files.
  checks = removeAttrs outputs.checks.${system} ["treefmt" "statix"];
  # Building the aggregate would also build every unchanged local package.
  packages = removeAttrs outputs.packages.${system} ["local-packages"];
in
  builtins.toJSON (builtins.listToAttrs (targets "checks" checks ++ targets "packages" packages))
