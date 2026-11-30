{
  config,
  featureResolver,
  ...
}: {
  dotfiles.flakeSystem.includes = [config.dotfiles.features.inference.ollama];
  dotfiles.features.inference.ollama = {
    checks = ./checks.nix;
    includes = [
      (featureResolver.when featureResolver.isDarwin [{homeManager = ./home-manager.nix;}])
      (featureResolver.when featureResolver.isLinux [{homeManager = ./home-manager-linux.nix;}])
      # NixOS runs Ollama as a system service from ./nixos.nix.
      (featureResolver.when featureResolver.isGenericLinux [{homeManager.services.ollama.enable = true;}])
    ];
    nixos = ./nixos.nix;
    homeManager.imports = [./home-manager-options.nix];
  };
}
