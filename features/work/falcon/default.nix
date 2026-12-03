{featureResolver, ...}: {
  dotfiles.features.work.falcon = {
    includes = [(featureResolver.when featureResolver.isNixos [{checks = ./checks.nix;}])];
    nixos = [./service.nix ./nixos.nix];

    inventory.nix.binaryCaches."cupboard.supply/t/laney/cache/falcon" = {
      publicKeys = ["cupboard-laney-2:qpgAuXaVoxE7uPvqcNdSdQgRTtVl8L3nxf0NeO/cQfo="];
      requiresCredentials = true;
    };
  };
}
