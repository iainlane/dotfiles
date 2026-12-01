{
  config,
  featureResolver,
  ...
}: {
  dotfiles.features.desktop.voxtype = {
    includes = [
      (featureResolver.when featureResolver.isLinux [
        {homeManager = ./home-manager-linux.nix;}
        (featureResolver.when config.dotfiles.features.inference.acceleration.vulkan [
          {homeManager.services.voxtype.settings.parakeet.gguf_backend = "vulkan";}
        ])
      ])
      (featureResolver.when featureResolver.isDarwin [{homeManager = ./home-manager-darwin.nix;}])
    ];
  };
}
