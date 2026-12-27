{config, ...}: let
  inherit (config.dotfiles) features halls;
in {
  dotfiles.hosts.melton = {
    hostname = "melton.local";
    inventoryModule.agentsview.archive.publishing.shared.certificate = ./melton/agentsview.pem;
    inventoryModule.ssh.loginKeyFiles = [./melton/ssh-login.pub];
    os = "darwin";
    arch = "aarch64";
    motd = halls.melton;
    features = [
      features.agentsview
      features.ai.claude-code.teamclaude.frontend
      features.ai.exa-mcp
      features.ai.rea
      features.inference.ollama
      features.inference.librechat
      features.inference.acceleration.metal
      features.base
      features.development
      features.desktop
      features.nixbuild-builder
      features.home
    ];

    homeModule = {
      config,
      secrets,
      ...
    }: {
      sops.secrets = {
        teamclaude-anthropic-api-key = {
          sopsFile = secrets.path "melton/user-teamclaude.yaml";
          key = "anthropic_api_key";
        };

        librechat-anthropic-api-key = {
          sopsFile = secrets.path "melton/user-librechat.yaml";
          key = "anthropic_api_key";
        };

        openrouter-api-key = {
          sopsFile = secrets.path "melton/user-librechat.yaml";
          key = "openrouter_api_key";
        };

        pi-openai-api-key = {
          sopsFile = secrets.path "melton/user-pi.yaml";
          key = "openai_api_key";
        };
      };

      dotfiles = {
        ai.openrouterApiKeyFile = config.sops.secrets.openrouter-api-key.path;
        ai.pi.openaiApiKeyFile = config.sops.secrets.pi-openai-api-key.path;
        agentsview.disabledAgents = ["warp"];
        claudeCode.teamclaude = {
          apiKeyAccounts.anthropic.apiKeyFile = config.sops.secrets.teamclaude-anthropic-api-key.path;
          accountSettings."iain@orangesquash.org.uk" = {
            allowExtraUsage = true;
            preferExtraUsage = true;
          };
          settings.quotaProbeSeconds = 300;
        };
        inference.librechat.anthropicKeyFile = config.sops.secrets.librechat-anthropic-api-key.path;
        git.signing.global.openpgp.key = "E352D5C51C5041D4";
        nixbuild.admin = true;
      };

      targets.darwin.defaults = {
        NSGlobalDomain.AppleShowAllExtensions = true;
      };
    };
  };
}
