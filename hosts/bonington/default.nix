{config, ...}: let
  inherit (config.dotfiles) features halls;
in {
  dotfiles.hosts.bonington = {
    os = "nixos";
    arch = "x86_64";
    channel = "stable";
    stateVersion = "25.05";
    motd = halls.bonington;
    features = [
      features.agentsview
      features.ai.exa-mcp
      features.base
      features.nixbuild-builder
      features.desktop
      features.development
      features.dp2
      features.dp2.migraphx
      features.cloud
      features.containers
      features.inference
      features.inference.acceleration.vulkan.integrated
      features.work
      features.work.claude-managed-settings
    ];

    systemModule = {
      imports = [
        ./hardware.nix
        ./disks.nix
        ./usbguard.nix
      ];

      boot.lanzaboote.bootCounting.initialTries = 2;
    };

    homeModule = {
      dotfiles.git.signing.global.ssh.key = "~/.ssh/id_ed25519";

      programs.git.settings.user.email = "iain.lane@chainguard.dev";
    };
  };
}
