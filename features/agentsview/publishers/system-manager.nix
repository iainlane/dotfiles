{
  config,
  hostInventory,
  inputs,
  inventoryViews,
  lib,
  ...
}: let
  common = import ../common.nix {inherit lib;};
  inherit ((import ../../../lib/sops-keys.nix {inherit lib;})) hasKey;
  inherit (inventoryViews.agentsview) server;

  describe = name: declaration: let
    identity = common.publisher declaration;
    passwordPath = inputs.secrets + "/${identity.passwordFile}";
    keyPath = inputs.secrets + "/${identity.secretsFile}";
  in {
    inherit identity passwordPath keyPath;
    passwordSecret = "${name}_agentsview_password";
    keySecret = "${name}_agentsview_client_key";
    environmentTemplate = "${name}-agentsview.env";
    ready =
      (import ../publisher-readiness.nix {
        inherit (identity) optional;
        keyPresent = hasKey keyPath common.privateKeySecret;
        serverPresent = server != null;
        certificatePresent = identity.hasCertificate;
        passwordPresent = builtins.pathExists passwordPath;
      }).activate;
  };

  publishers = lib.mapAttrs describe hostInventory.agentsview.publishers;
  ready = lib.filterAttrs (_: publisher: publisher.ready) publishers;
in {
  options.dotfiles.agentsview.publishers = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule {
      options = {
        machine = lib.mkOption {
          type = lib.types.str;
          description = "The archive identity and database role.";
        };
        secretsFile = lib.mkOption {
          type = lib.types.str;
          description = "Path, relative to the `secrets` input, of the sops file containing the client key.";
        };
        ready = lib.mkOption {
          type = lib.types.bool;
          description = "Whether the server, the certificate, the password and the client key all exist, so the archive can be uploaded.";
        };
        environmentFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          description = "The rendered file that sets `AGENTSVIEW_PG_URL`, or null when the archive is not ready.";
        };
      };
    });
    readOnly = true;
    description = "The archives that services on this host upload, keyed by their names in the host's inventory.";
  };

  config = {
    dotfiles.agentsview.publishers =
      lib.mapAttrs (_: publisher: {
        inherit (publisher.identity) machine secretsFile;
        inherit (publisher) ready;
        environmentFile =
          if publisher.ready
          then config.sops.templates.${publisher.environmentTemplate}.path
          else null;
      })
      publishers;

    sops = {
      secrets =
        lib.concatMapAttrs (_: publisher: {
          ${publisher.passwordSecret} = {
            sopsFile = publisher.passwordPath;
            key = common.passwordSecret;
          };
          ${publisher.keySecret} = {
            sopsFile = publisher.keyPath;
            key = common.privateKeySecret;
            mode = "0400";
          };
        })
        ready;

      templates = lib.mapAttrs' (_: publisher:
        lib.nameValuePair publisher.environmentTemplate {
          content = ''
            AGENTSVIEW_PG_URL=${common.dsn {
              inherit server;
              inherit (publisher.identity) machine;
              password = config.sops.placeholder.${publisher.passwordSecret};
              certificate = publisher.identity.certificatePath;
              key = config.sops.secrets.${publisher.keySecret}.path;
            }}
          '';
        })
      ready;
    };
  };
}
