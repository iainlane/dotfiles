# The instances of the systems in `dotfiles.systems`. A system's consumers are
# the hosts that satisfy its `usedBy` condition. Each consumer's parameters are
# evaluated against the system's parameter options, and consumers with equal
# parameters share one instance.
{
  lib,
  featureResolver,
}: rec {
  # The parameter options that every system has.
  parameterBase = {
    options = {
      system = lib.mkOption {
        type = lib.types.str;
        description = "The Nix system string that the instance is built for.";
      };

      channel = lib.mkOption {
        type = lib.types.enum ["stable" "unstable"];
        description = "The nixpkgs channel that the instance is built from.";
      };
    };
  };

  evalParameters = definition: values:
    removeAttrs
    (lib.evalModules {
      modules = [
        parameterBase
        {options = definition.parameters;}
        {config = values;}
      ];
    }).config ["_module"];

  instanceKey = builtins.toJSON;

  consumersOf = definition: lib.filterAttrs (_: host: featureResolver.appliesToHost host definition.usedBy);

  parametersOf = definition: host: evalParameters definition (definition.parametersFor host);

  # The parameters of each distinct instance that the consumers need, by key.
  instancesOf = definition: hosts:
    lib.listToAttrs (map (host: let
      parameters = parametersOf definition host;
    in
      lib.nameValuePair (instanceKey parameters) parameters) (lib.attrValues (consumersOf definition hosts)));

  # For each host, the key of the instance that it consumes of each system.
  keysFor = systems:
    lib.mapAttrs (_: host:
      lib.mapAttrs (_: definition: instanceKey (parametersOf definition host))
      (lib.filterAttrs (_: definition: featureResolver.appliesToHost host definition.usedBy) systems));
}
