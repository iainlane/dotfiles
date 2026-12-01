# The MCP servers that a system's features contribute through the
# `mcpServers` class.
{lib, ...}: {
  options.servers = lib.mkOption {
    type = lib.types.attrsOf (import ./mcp-server-type.nix {inherit lib;});
    default = {};
    apply = lib.mapAttrs (name: server:
      if server.stdio == null && server.remote == null
      then throw "The MCP server ${name} has neither a stdio nor a remote form."
      else server);
    description = "MCP servers for the AI harnesses, keyed by name.";
  };
}
