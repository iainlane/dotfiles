{
  declareSopsSecrets ? true,
  secretPath ? null,
}: {
  config,
  hostConfig,
  inputs,
  lib,
  pkgs,
  pkgs-unstable,
  ...
}: let
  registry = pkgs-unstable.mcpServerRegistry;
  remoteServers = import ./mcp-remote-servers.nix;

  resolvedSecretPath =
    if secretPath != null
    then secretPath
    else name: config.sops.secrets.${name}.path;

  exaServer = {apiKeyFile}:
    pkgs.mkMcpRemoteServer {
      name = "exa";
      inherit (remoteServers.exa) url;
      envFiles.EXA_API_KEY = apiKeyFile;
      headerEnv.${remoteServers.exa.token.header} = "EXA_API_KEY";
    };

  hostSecretServerDefinitions = {
    exa = {
      file = "user-exa.yaml";
      key = "exa_api_key";
      server = apiKeyFile: exaServer {inherit apiKeyFile;};
      nativeServer = apiKeyFile: {
        inherit (remoteServers.exa) url;
        sourceCommand = (exaServer {inherit apiKeyFile;}).command;
        headerFiles.${remoteServers.exa.token.header} = {
          file = apiKeyFile;
          prefix = "";
        };
      };
    };
  };

  availableSecretServers =
    lib.filterAttrs
    (_name: definition: builtins.pathExists (inputs.secrets + "/${hostConfig.name}/${definition.file}"))
    hostSecretServerDefinitions;

  secretServers = {
    servers = lib.mapAttrs (_name: definition: definition.server (resolvedSecretPath definition.key)) availableSecretServers;

    nativeServers = lib.mapAttrs (_name: definition: definition.nativeServer (resolvedSecretPath definition.key)) availableSecretServers;

    sopsSecrets =
      lib.optionalAttrs declareSopsSecrets
      (lib.mapAttrs' (
          _name: definition:
            lib.nameValuePair definition.key {
              sopsFile = inputs.secrets + "/${hostConfig.name}/${definition.file}";
            }
        )
        availableSecretServers);
  };

  servers = registry.servers // secretServers.servers;

  # Servers use one common shape (`url` for remote, `command`/`args` for
  # local); this module seeds the set and features add to it, with the module
  # system merging the definitions. Each harness applies its own transform to
  # produce its own output format.
  serverType = with lib.types; attrsOf (attrsOf (pkgs.formats.json {}).type);
in {
  options.dotfiles.ai = {
    mcpServers = lib.mkOption {
      type = serverType;
      default = {};
      description = "MCP servers offered to the AI harnesses.";
    };

    bundles = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options.mcpServers = lib.mkOption {
          type = serverType;
          default = {};
          description = "MCP servers in the bundle. They are merged into dotfiles.ai.mcpServers.";
        };
      });
      default = {};
      description = ''
        Named groups of shared MCP servers and skills. A feature that adds
        several of them declares them in one bundle, so a harness that
        excludes the bundle leaves out everything that the feature adds.
      '';
    };

    mcpNativeServers = lib.mkOption {
      default = {};
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          url = lib.mkOption {type = lib.types.str;};
          sourceCommand = lib.mkOption {type = lib.types.str;};
          headerFiles = lib.mkOption {
            default = {};
            type = lib.types.attrsOf (lib.types.submodule {
              options = {
                file = lib.mkOption {type = lib.types.str;};
                prefix = lib.mkOption {
                  type = lib.types.str;
                  default = "";
                };
              };
            });
          };
        };
      });
      description = "Native HTTP metadata for shared MCP servers whose other clients use stdio wrappers. sourceCommand identifies the corresponding shared definition; header files are read only by the host consumer.";
    };
  };

  config = lib.mkMerge [
    {
      dotfiles.ai.mcpServers = lib.mkMerge ([servers] ++ lib.mapAttrsToList (_: bundle: bundle.mcpServers) config.dotfiles.ai.bundles);
      dotfiles.ai.mcpNativeServers =
        {
          context7 = {
            inherit (remoteServers.context7) url;
            sourceCommand = registry.servers.context7.command;
            headerFiles = {};
          };
        }
        // secretServers.nativeServers;
    }

    (lib.mkIf (secretServers.sopsSecrets != {}) {
      sops.secrets = secretServers.sopsSecrets;
    })
  ];
}
