{
  lib,
  mcpServersFor,
  pkgs,
  ...
}: {
  home.file."Library/Application Support/Claude/claude_desktop_config.json" = {
    # Claude Desktop rewrites this file itself, so home-manager replaces it.
    force = true;
    source = import ./config-file.nix {
      inherit lib pkgs;
      servers = mcpServersFor "claude-desktop";
    };
  };
}
