{
  config,
  featureResolver,
  ...
}: {
  dotfiles = {
    flakeSystem.includes = [config.dotfiles.features.inference.librechat];

    features.inference.librechat = {
      # LibreChat offers the shared MCP servers and instructions, which `ai`
      # provides. It sets AgentsView's and Ollama's options, so it includes
      # their settings children. Their parent features would start the
      # services.
      includes = with config.dotfiles.features; [ai agentsview.settings inference.ollama.settings];

      checks = [
        ({pkgs, ...}: {inherit (pkgs) librechat-guest librechat-runtime;})
        (import ./workspace-check.nix)
        (import ./home-manager-check.nix {
          inherit featureResolver;
          inherit (config.dotfiles) features modelCatalog;
          guestDefinition = config.dotfiles.systems.librechat-guest;
        })
      ];
      homeManager = ./home-manager.nix;
      nixos = {username, ...}: {
        users.users.${username} = {
          linger = true;
          extraGroups = ["kvm"];
        };
      };

      guest.nixos = ./guest/nixos.nix;
    };

    # One guest for each architecture and channel of the LibreChat hosts. The
    # guest follows its host's channel, so a stable host's closure contains one
    # NixOS base.
    systems.librechat-guest = {
      os = "nixos";
      stateVersion = "26.05";
      usedBy = config.dotfiles.features.inference.librechat;
      parametersFor = host: {
        system = "${host.arch}-linux";
        inherit (host) channel;
      };
      features = with config.dotfiles.features; [
        inference.librechat.guest
        ai.skills
        ai.mcp
        agentsview.skills
      ];
    };
  };
}
