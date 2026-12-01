# Systems that the hosts consume, such as a virtual machine image that a host
# runs. Each entry in `dotfiles.systems` is composed from its own features,
# and is built once for each distinct set of parameters that its consumers
# need (see lib/system-instances.nix).
{
  config,
  featureResolver,
  inputs,
  lib,
  withSystem,
  ...
}: let
  systemInstances = import ../../lib/system-instances.nix {inherit lib featureResolver;};
  inherit (import ../../lib/channels.nix {inherit inputs;}) channelFor;
  inherit (import ../../lib/ai/agent-resources.nix {inherit lib featureResolver;}) evalAgentSkills evalMcpServers;
  inherit (config.dotfiles) hosts systems;

  consumerConditionType = lib.mkOptionType {
    name = "consumerCondition";
    description = "feature, list of features or predicate";
    descriptionClass = "noun";
    check = value:
      lib.isFunction value
      || featureResolver.featureType.check value
      || (lib.isList value && lib.all featureResolver.featureType.check value);
    merge = lib.mergeEqualOption;
  };

  systemModule = {name, ...}: {
    options = {
      name = lib.mkOption {
        type = lib.types.str;
        readOnly = true;
        default = name;
        description = "The system's key in `dotfiles.systems`.";
      };

      os = lib.mkOption {
        type = lib.types.enum ["nixos"];
        description = "The operating system that the instances run.";
      };

      features = lib.mkOption {
        type = lib.types.listOf featureResolver.featureType;
        default = [];
        description = "Entries of `dotfiles.features`. Each one brings the features it includes.";
      };

      excludes = lib.mkOption {
        type = lib.types.listOf featureResolver.featureType;
        default = [];
        description = "Entries of `dotfiles.features` that the system drops.";
      };

      stateVersion = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "The value of `system.stateVersion`. Leave it null when a feature of the system sets it.";
      };

      usedBy = lib.mkOption {
        type = consumerConditionType;
        description = "The hosts that consume the system: those with this feature, or those that satisfy this predicate.";
      };

      parameters = lib.mkOption {
        type = lib.types.attrsOf lib.types.raw;
        default = {};
        description = "Option declarations for the parameters beyond `system` and `channel`.";
      };

      parametersFor = lib.mkOption {
        type = lib.types.functionTo (lib.types.attrsOf lib.types.anything);
        description = "The parameters of the instance that a consumer needs, given the consumer's host record.";
      };
    };
  };

  build = definition: parameters:
    withSystem parameters.system ({
      pkgs,
      pkgs-stable,
      ...
    }: let
      packageSets = channelFor {
        inherit (parameters) channel;
        inherit pkgs pkgs-stable;
      };
      context = featureResolver.contextFor {
        inherit (parameters) system channel;
        inherit (definition) os;
      };
      selection = {
        inherit context;
        inherit (definition) name features excludes;
      };
      moduleArgs = {
        inherit inputs;
        inherit (parameters) system;
        inherit (packageSets) nixpkgs;
        systemParameters = parameters;
        pkgs-stable = packageSets.stable;
        pkgs-unstable = packageSets.unstable;
      };
    in
      packageSets.nixpkgs.lib.nixosSystem {
        inherit (parameters) system;
        pkgs = packageSets.primary;
        modules =
          featureResolver.modulesFor {
            class = "nixos";
            inherit context;
            inherit (featureResolver.resolveSelection selection) ordered;
          }
          ++ lib.optional (definition.stateVersion != null) {system.stateVersion = definition.stateVersion;};
        specialArgs = let
          resources =
            selection
            // {
              specialArgs = moduleArgs // {pkgs = packageSets.primary;};
            };
        in
          moduleArgs
          // {
            agentSkills = evalAgentSkills resources;
            mcpServers = (evalMcpServers resources).servers;
          };
      });

  instances = lib.mapAttrs (_: definition: lib.mapAttrs (_: build definition) (systemInstances.instancesOf definition hosts)) systems;
in {
  options.dotfiles.systems = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule systemModule);
    default = {};
    description = "Systems that the hosts consume, each composed from its own features.";
  };

  config.perSystem = {pkgs, ...}: {
    checks = import ./checks.nix {inherit lib featureResolver;} {inherit pkgs;};
  };

  config._module.args = {
    # The instances that each host consumes, by system name.
    systemsFor = lib.mapAttrs (_: lib.mapAttrs (name: key: instances.${name}.${key})) (systemInstances.keysFor systems hosts);

    # Builds an instance of a system for any parameters, for checks.
    buildSystem = name: values: build systems.${name} (systemInstances.evalParameters systems.${name} values);
  };
}
