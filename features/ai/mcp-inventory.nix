{lib, ...}: let
  harnesses = import ../../lib/ai/harnesses.nix {inherit lib;};
in {
  options.ai.mcpServers.exclude = lib.mkOption {
    type = lib.types.submodule {
      options = lib.genAttrs (lib.remove "librechat" harnesses.names) (_:
        lib.mkOption {
          type = lib.types.listOf lib.types.nonEmptyStr;
          default = [];
          description = "MCP servers to omit from this harness on this host.";
        });
    };
    default = {};
    description = "Host-wide MCP server exclusions by harness.";
  };
}
