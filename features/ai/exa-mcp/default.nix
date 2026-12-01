# The Exa search server. It needs an API key from the host's secrets, so the
# hosts with a key include this feature. A host without the secrets file
# leaves the server out until the file exists.
let
  inherit (import ../../../lib/ai/mcp-remote-servers.nix) exa;
in {
  dotfiles.features.ai.exa-mcp.mcpServers.servers.exa.remote = {
    inherit (exa) url;
    auth.header = {
      name = exa.token.header;
      secret = {
        file = "user-exa.yaml";
        key = "exa_api_key";
      };
    };
  };
}
