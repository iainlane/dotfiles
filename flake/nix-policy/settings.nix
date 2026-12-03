{
  lib,
  config,
  hostInventories,
  ...
}: let
  cacheSettings = import ../../lib/nix/cache-settings.nix;
  nixbuild = import ../../lib/nixbuild.nix {inherit lib;};

  caches = import ./caches.nix {inherit lib;} {
    shared = cacheSettings.binaryCaches;
    builderCaches.nixbuild = nixbuild.binaryCaches.${nixbuild.builderAlias};
    publishTenant = "cupboard.supply/t/laney";
    inherit hostInventories;
  };

  inherit (caches) remoteSubstituters remoteTrustedKeys substituterConfig publishSubstituterConfig;

  evaluationConfig = builtins.readFile ../../lib/nix/evaluation.conf;
  ciConfig = evaluationConfig + substituterConfig;
  publishCiConfig = evaluationConfig + publishSubstituterConfig;

  settingsModule = binaryCaches: let
    settings =
      caches.hostSettings binaryCaches
      // {
        trusted-users = cacheSettings.trustedUsers;
        builders-use-substitutes = true;
        extra-experimental-features = ["configurable-impure-env"];
      };
  in {
    # Under Determinate Nix, nix-darwin ignores `nix.settings`. Its adapter
    # applies these settings through `determinateNix.customSettings`.
    _module.args.nixCacheSettings = settings;

    # NixOS and the installer images render `nix.settings` into
    # `/etc/nix/nix.conf` in the ordinary way. Under system-manager,
    # `os/generic-linux/system.nix` disables the upstream nix module and
    # writes `/etc/nix/nix.custom.conf` from this attribute itself.
    nix.settings = settings;
  };

  substitutersModule = {hostInventory, ...}: settingsModule hostInventory.nix.binaryCaches;
  sharedSubstitutersModule = settingsModule {};
in {
  options.flake.nix = lib.mkOption {
    readOnly = true;
    type = lib.types.submodule {
      options =
        lib.genAttrs ["substituterConfig" "publishSubstituterConfig" "ciConfig" "publishCiConfig"]
        (_: lib.mkOption {type = lib.types.str;})
        // {
          publishInputs = lib.mkOption {
            type = lib.types.submodule {
              options =
                lib.genAttrs ["trustedPublicKey" "builders" "builderKnownHosts" "githubKnownHost" "remoteSubstituters" "remoteTrustedKeys"]
                (_: lib.mkOption {type = lib.types.str;});
            };
          };
        };
    };
  };
  config.flake.nix = {
    inherit (config.dotfiles.nix) substituterConfig publishSubstituterConfig ciConfig publishCiConfig publishInputs;
  };
  options.dotfiles.nix = lib.mkOption {
    type = lib.types.submodule {
      options = {
        substitutersModule = lib.mkOption {
          type = lib.types.deferredModule;
          description = "Module setting the substituters and their public keys, applied by each OS adapter to whichever module system builds the host. The host trusts the shared caches and the caches in its inventory.";
        };
        sharedSubstitutersModule = lib.mkOption {
          type = lib.types.deferredModule;
          description = "Module setting the shared substituters and their public keys, for a system without a host inventory, such as an installer.";
        };
        substituterConfig = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Nix settings for shared binary caches.";
        };
        publishSubstituterConfig = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Nix cache settings for the laney publisher's OIDC read session.";
        };
        ciConfig = lib.mkOption {
          type = lib.types.str;
          description = "Nix evaluation policy and shared binary caches for configuration validation.";
        };
        publishCiConfig = lib.mkOption {
          type = lib.types.str;
          description = "Nix evaluation policy and caches for the laney publisher's OIDC read session.";
        };
        publishInputs = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = {};
          description = "Values the cupboard publish workflow writes into its own `nix.conf` and SSH config, where no module system is available.";
        };
      };
    };
    default = {};
  };

  config.dotfiles = {
    inventorySchema = ./inventory-schema.nix;

    nix = {
      inherit substitutersModule sharedSubstitutersModule substituterConfig publishSubstituterConfig ciConfig publishCiConfig;

      publishInputs = {
        # The cupboard cache's public key. The publish workflow trusts this key
        # alone, so a path signed by another cupboard tenant is refused.
        trustedPublicKey = lib.head cacheSettings.binaryCaches."cupboard.supply/t/laney".publicKeys;

        # The builders setting for CI, with one entry for each system because
        # nixbuild.net supports different features on each. The workflow's SSH
        # config supplies the nixbuild.net token, so the key-path column is `-`.
        builders =
          lib.concatMapStringsSep ";" (system: "ssh://${nixbuild.hostName} ${system} - ${toString nixbuild.maxJobs} ${toString nixbuild.speedFactor} ${lib.concatStringsSep "," nixbuild.supportedFeatures.${system}} -")
          nixbuild.systems;

        builderKnownHosts = "${nixbuild.hostName} ${nixbuild.hostKey}";

        githubKnownHost = "github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

        inherit remoteSubstituters remoteTrustedKeys;
      };
    };
  };
}
