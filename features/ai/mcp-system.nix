# The MCP servers that the host's features contribute, for the harness
# configuration that system modules write, such as Codex's /etc copy. System
# modules receive `mcpServersFor`, as Home Manager modules do (see ./mcp.nix).
{
  hostConfig,
  hostInventory,
  lib,
  mcpServers,
  pkgs,
  secrets,
  ...
}: let
  mcp = import ../../lib/ai/mcp-servers.nix {inherit lib;};

  # A system module cannot read the user's Home Manager configuration, so
  # the path of the user's sops secret is written out here. It has to stay
  # equal to `sops.defaultSymlinkPath` in that configuration. No module in
  # this repository sets that option, so it keeps sops-nix's default of
  # `xdg.configHome` plus `sops-nix/secrets`.
  secretFile = secret:
    if secrets.exists "${hostConfig.name}/${secret.file}"
    then "${hostConfig.homeDirectory}/.config/sops-nix/secrets/${secret.key}"
    else null;
in {
  _module.args.mcpServersFor = harness:
    mcp.forHarness {
      servers = mcpServers;
      hostExclusions = hostInventory.ai.mcpServers.exclude or {};
      inherit harness secretFile;
      inherit (pkgs) mkMcpRemoteServer;
    };
}
