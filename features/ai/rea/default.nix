{config, ...}: {
  dotfiles.features.ai.rea = {
    checks = import ./checks.nix {
      features = config.dotfiles.features;
    };
    homeManager = ./home-manager.nix;
    agentSkills = ./agent-skills.nix;
    mcpServers = ./mcp-servers.nix;
  };

  dotfiles.flakeSystem.includes = [config.dotfiles.features.ai.rea];
}
