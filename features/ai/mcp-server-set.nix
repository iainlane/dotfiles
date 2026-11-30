{
  config,
  lib,
  pkgs,
  pkgs-unstable,
  ...
}: let
  registry = pkgs-unstable.mcpServerRegistry;
  remoteServers = import ../../lib/ai/mcp-remote-servers.nix;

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
        Named groups of shared MCP servers. A feature that adds several of
        them declares them in one bundle, so a harness that excludes the
        bundle leaves out every server that the feature adds.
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

  config.dotfiles.ai = {
    mcpServers = lib.mkMerge ([registry.servers] ++ lib.mapAttrsToList (_: bundle: bundle.mcpServers) config.dotfiles.ai.bundles);
    mcpNativeServers.context7 = {
      inherit (remoteServers.context7) url;
      sourceCommand = registry.servers.context7.command;
      headerFiles = {};
    };
  };
}
