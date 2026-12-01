# One MCP server, as a feature contributes it through the `mcpServers` class.
#
# A server has a `stdio` form, which a harness runs as a local command, a
# `remote` form, which a harness connects to over HTTP, or both. Each harness
# chooses one of the forms (see ./mcp-servers.nix).
{lib}: let
  harnesses = import ./harnesses.nix {inherit lib;};

  secretType = lib.types.submodule {
    options = {
      file = lib.mkOption {
        type = lib.types.str;
        description = "The sops file in the consuming host's directory of the secrets repository.";
      };
      key = lib.mkOption {
        type = lib.types.str;
        description = "The key of the secret in that file.";
      };
    };
  };

  authType = lib.types.attrTag {
    none = lib.mkOption {
      type = lib.types.submodule {};
      description = "The server needs no authentication.";
    };
    oauth = lib.mkOption {
      type = lib.types.submodule {};
      description = "The client runs the server's OAuth flow and keeps the credentials.";
    };
    header = lib.mkOption {
      type = lib.types.submodule {
        options = {
          name = lib.mkOption {
            type = lib.types.str;
            description = "The HTTP header that carries the secret.";
          };
          prefix = lib.mkOption {
            type = lib.types.str;
            default = "";
            description = "Text that the header value starts with, before the secret.";
          };
          secret = lib.mkOption {
            type = secretType;
            description = "The secret, which each consumer resolves on its own host.";
          };
        };
      };
      description = "The server needs a secret in an HTTP header.";
    };
  };
in
  lib.types.submodule {
    options = {
      stdio = lib.mkOption {
        type = lib.types.nullOr (lib.types.attrsOf lib.types.anything);
        default = null;
        description = "The local command, as `command`, `args` and `env`.";
      };

      remote = lib.mkOption {
        type = lib.types.nullOr (lib.types.submodule {
          options = {
            url = lib.mkOption {
              type = lib.types.str;
              description = "The server's HTTP endpoint.";
            };
            auth = lib.mkOption {
              type = authType;
              default.none = {};
              description = "How the client authenticates to the server.";
            };
          };
        });
        default = null;
        description = "The HTTP endpoint and its authentication.";
      };

      harnesses = lib.mkOption {
        type = lib.types.attrTag {
          only = lib.mkOption {
            type = lib.types.listOf harnesses.type;
            description = "The harnesses that receive the server.";
          };
          except = lib.mkOption {
            type = lib.types.listOf harnesses.type;
            description = "Harnesses that do not receive the server. All other harnesses receive it.";
          };
        };
        default.except = [];
        description = "Which harnesses receive the server.";
      };
    };
  }
