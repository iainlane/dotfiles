# The Cloudflare MCP servers: the account-level server and the documentation
# server. Cloudflare is personal infrastructure, so features include this on
# the hosts that should reach it. The documentation server is open, and each
# MCP client runs the account server's OAuth flow and keeps its credentials.
let
  remoteServers = import ../../../lib/ai/mcp-remote-servers.nix;
in {
  dotfiles.features.ai.cloudflare-mcp.mcpServers.servers = {
    cloudflare.remote = {
      inherit (remoteServers.cloudflare) url;
      auth.oauth = {};
    };

    cloudflare-docs.remote.url = remoteServers.cloudflare-docs.url;
  };
}
