{
  pkgs,
  inputs,
  lib,
  mcpServersFor,
  ...
}: {
  home.packages = [
    inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-desktop
  ];

  xdg.configFile."Claude/claude_desktop_config.json" = {
    # Claude Desktop rewrites this file itself, so home-manager replaces it.
    force = true;
    source = import ./config-file.nix {
      inherit lib pkgs;
      servers = mcpServersFor "claude-desktop";
    };
  };
}
