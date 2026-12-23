{
  dotfiles.features.base.neovim = {
    homeManager = ./home-manager.nix;
    checks = ./loader-check.nix;
  };
}
