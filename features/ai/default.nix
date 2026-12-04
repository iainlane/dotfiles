{
  inputs,
  config,
  lib,
  ...
}: let
  promptOutputs = import ./prompt-conformance.nix {
    inherit inputs lib;
    inherit (config.dotfiles) modelCatalog;
  };
  children = config.dotfiles.features.ai;
in {
  imports = [
    ./model-catalogue.nix
    ./antigravity-cli
    ./claude-code
    ./claude-desktop
    ./cloudflare-mcp
    ./codex
    ./copilot-cli
    ./crush
    ./exa-mcp
    ./herdr
    ./opencode
    ./pi
    ./rea
    ./t3code
  ];

  dotfiles = {
    flakeSystem.includes = [config.dotfiles.features.ai];
    inventorySchema = ./mcp-inventory.nix;

    features.ai = {
      inherit (promptOutputs) apps;
      checks = [promptOutputs.checks ./credentials-check.nix ./mcp-server-check.nix ./skill-tree-check.nix];
      # Hosts or features must explicitly include claude-desktop, cloudflare-mcp
      # and exa-mcp.
      includes = with children; [
        skills
        mcp
        antigravity-cli
        copilot-cli
        crush
        herdr
        opencode
        pi
        claude-code
        codex
        t3code
      ];

      homeManager = [
        ./provider-credentials.nix
        ./unstable-hm-modules.nix
        ./mcp.nix
        ./prose-lint.nix
        ./skills.nix
      ];

      skills.agentSkills = ./shared-skills.nix;
      mcp.mcpServers = ./mcp-servers.nix;
    };
  };
}
