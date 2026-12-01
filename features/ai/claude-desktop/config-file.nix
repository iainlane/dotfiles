# The claude_desktop_config.json the app reads, rendered from Claude
# Desktop's MCP server entries.
{
  lib,
  pkgs,
  servers,
}: let
  # Claude Desktop loads remote connectors from its account settings. Servers
  # managed through claude_desktop_config.json use its stdio interface.
  mkMcpServer = name: server:
    if server ? url
    then
      pkgs.mkMcpRemoteServer {
        inherit name;
        inherit (server) url;
        headers = server.headers or {};
      }
    else server;
in
  pkgs.writeText "claude_desktop_config.json" (
    builtins.toJSON {
      mcpServers = lib.mapAttrs mkMcpServer servers;
      preferences = {
        menuBarEnabled = false;
        coworkScheduledTasksEnabled = true;
        sidebarMode = "chat";
        coworkWebSearchEnabled = true;
      };
    }
  )
