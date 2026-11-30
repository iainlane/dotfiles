# The Exa search server. It needs an API key from the host's secrets, so the
# hosts with a key include this feature. The MCP server set is read at both
# the Home Manager and the OS level, so the feature has a module for each.
{
  dotfiles.features.ai.exa-mcp = {
    homeManager = ./home-manager.nix;
    system = ./system.nix;
  };
}
