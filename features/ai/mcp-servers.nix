# The `mcpServers` contribution of `ai.mcp`: the servers that mcp-servers-nix
# defines, as stdio commands. A server that also has a public HTTP endpoint
# in lib/ai/mcp-remote-servers.nix gets that as its remote form.
{
  lib,
  pkgs-unstable,
  ...
}: let
  remoteServers = import ../../lib/ai/mcp-remote-servers.nix;
in {
  servers =
    lib.mapAttrs (name: server:
      {stdio = server;}
      // lib.optionalAttrs (remoteServers ? ${name}) {
        remote.url = remoteServers.${name}.url;
      })
    pkgs-unstable.mcpServerRegistry.servers;
}
