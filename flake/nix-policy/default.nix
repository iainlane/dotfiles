{
  config,
  lib,
  featureResolver,
  hostResults,
  ...
}: let
  hostCaches = import ./checks/host-caches.nix {
    inherit lib hostResults featureResolver;
    inherit (config.dotfiles) hosts;
  };
  evaluation = import ./checks/evaluation.nix {inherit lib;};
  caches = import ./checks/caches.nix {inherit lib;};
in {
  imports = [./settings.nix];
  options.flake.evaluation = lib.mkOption {
    readOnly = true;
    type = lib.types.submodule {
      options = {
        inventory = lib.mkOption {type = lib.types.str;};
        shards = lib.mkOption {type = lib.types.lazyAttrsOf lib.types.str;};
        remainingChecks = lib.mkOption {type = lib.types.str;};
      };
    };
  };

  config.flake.evaluation = import ../../scripts/evaluation-shards.nix {
    targets = config.flake.cupboardOutputs;
    inherit (config.flake) checks;
  };

  config.perSystem = {
    pkgs,
    system,
    ...
  }: {
    checks = lib.mkMerge [
      (hostCaches {inherit pkgs system;})
      (evaluation {inherit pkgs;})
      (caches {inherit pkgs;})
    ];
  };
}
