# Home Manager assembly: the modules, special arguments and builders that the OS
# adapters use for a host's Home Manager configuration, whether embedded or
# standalone.
{
  inputs,
  lib,
  featureResolver,
}: let
  inherit (featureResolver) resolveFeatures;
  inherit (import ./ai/agent-resources.nix {inherit lib featureResolver;}) evalAgentSkills evalMcpServers;
  inherit (import ./sops.nix {inherit inputs lib;}) mkHomeSopsModule;
  inherit (import ./channels.nix {inherit inputs;}) channelFor;

  # The unstable home-manager modules grafted on by
  # Home Manager modules on every host get unstable's `lib.hm`, which has
  # helpers (such as `generators.mkDAGOrderedJsonFormat`) that the stable
  # channel's `lib.hm` does not yet have. On a stable host, extend the stable
  # lib with unstable's `lib.hm` and pass it to the home-manager modules
  # through the special args, so both the embedded and standalone
  # configurations receive it. Special args take precedence over the
  # home-manager module's own `lib`, so the extended lib replaces it without
  # rebuilding the stable source.
  unstableHmLib = pkgs-stable:
    pkgs-stable.lib.extend (
      self: super: let
        hmLib = import "${inputs.home-manager}/modules/lib" {lib = self;};
      in {
        hm = hmLib;
        maintainers = super.maintainers // hmLib.maintainers;
      }
    );
in rec {
  mkHomeModules = {
    hostConfig,
    username,
  }:
    resolveFeatures {
      class = "homeManager";
      inherit hostConfig;
    }
    ++ [
      hostConfig.homeModule
      {
        home = {
          inherit username;
          inherit (hostConfig) homeDirectory;
        };
      }
    ];

  # The special arguments every Home Manager module receives, whether its host's
  # configuration is standalone or embedded in a system configuration. Each OS
  # adapter builds this set for its host, so a module written for one OS finds
  # the same arguments on the others.
  #
  # `pkgs` and `pkgs-stable` are the package sets flake-parts instantiated for
  # the host's system.
  mkHomeSpecialArgs = {
    hostConfig,
    hostInventory,
    inventoryViews,
    modelCatalog,
    pkgs,
    pkgs-stable,
    systems,
  }: let
    channel = channelFor {
      inherit (hostConfig) channel;
      inherit pkgs pkgs-stable;
    };
    resources = {
      context = featureResolver.contextForHost hostConfig;
      inherit (hostConfig) name features excludes;
      specialArgs = {
        inherit inputs;
        inherit (hostConfig) system;
        pkgs = channel.primary;
        pkgs-unstable = channel.unstable;
      };
    };
  in
    {
      inherit inputs hostConfig hostInventory inventoryViews modelCatalog systems;
      inherit (hostConfig) system flakePath;
      secrets = import ./secrets.nix {inherit inputs lib;};
      defaultModels = modelCatalog.defaults;
      pkgs-stable = channel.stable;
      pkgs-unstable = channel.unstable;
      agentSkills = evalAgentSkills resources;
      mcpServers = (evalMcpServers resources).servers;
    }
    // lib.optionalAttrs (hostConfig.channel == "stable") {
      lib = unstableHmLib channel.stable;
    };

  # The home-manager settings module for the nix-darwin embedding.
  mkEmbeddedHomeManager = {
    username,
    homeDefinition,
  }: {
    home-manager = {
      useGlobalPkgs = true;
      useUserPackages = true;
      users.${username}.imports = homeDefinition.modules;
      inherit (homeDefinition) extraSpecialArgs;
    };
  };

  mkHomeConfiguration = {
    homeManager,
    pkgs,
    modules,
    extraSpecialArgs ? {},
  }:
    homeManager.lib.homeManagerConfiguration {
      inherit pkgs extraSpecialArgs;
      modules =
        modules
        ++ [
          ({
            config,
            options,
            ...
          }: {
            # Home Manager's nixpkgs module imports nixpkgs again and sets the
            # result as `pkgs` at normal priority, which replaces the `pkgs`
            # passed here.
            _module.args.pkgs = lib.mkForce pkgs;

            # Home Manager defines `nixpkgs.config` once with `mkDefault` and
            # `nixpkgs.overlays` once, both from `pkgs`. Any other definition
            # comes from a module and would be ignored.
            assertions = [
              {
                assertion =
                  lib.length options.nixpkgs.config.definitions
                  == 1
                  && options.nixpkgs.config.highestPrio == (lib.mkDefault null).priority
                  && lib.length options.nixpkgs.overlays.definitions == 1
                  && config.nixpkgs.system == pkgs.stdenv.hostPlatform.system;
                message = "Standalone Home Manager configurations use the host's package set, so nixpkgs.config, nixpkgs.overlays and a different nixpkgs.system have no effect. Change flake/local-packages/context.nix instead.";
              }
            ];
          })
        ];
    };

  # A host's standalone Home Manager configuration, built from the host's
  # channel, in the form that an OS adapter's `home` function returns.
  mkStandaloneHome = {
    channel,
    homeDefinition,
  }: let
    standalone = mkHomeConfiguration {
      homeManager = channel.home-manager;
      pkgs = channel.primary;
      inherit (homeDefinition) modules extraSpecialArgs;
    };
  in {
    inherit (standalone) config;
    inherit standalone;
  };

  # Assemble the modules and special arguments for a host's Home Manager
  # configuration.
  mkHomeDefinition = {
    hostConfig,
    username,
    homeSpecialArgs,
  }: {
    modules =
      mkHomeModules {inherit hostConfig username;}
      ++ [
        inputs.sops-nix.homeManagerModules.sops
        (mkHomeSopsModule {inherit hostConfig;})
      ];
    extraSpecialArgs = homeSpecialArgs;
  };
}
