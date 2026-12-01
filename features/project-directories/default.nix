{config, ...}: {
  dotfiles.flakeSystem.includes = [config.dotfiles.features.project-directories];
  dotfiles.features.project-directories = {
    checks = ./check.nix;
    homeManager = ./home-manager.nix;
  };
}
