{
  config,
  featureResolver,
  ...
}: let
  inherit (config.dotfiles) features;
in {
  dotfiles.features.dp2 = {
    includes = [
      (featureResolver.when featureResolver.isNixos [
        {checks = import ./checks.nix {inherit features featureResolver;};}
      ])
      (featureResolver.when features.desktop.gnome [
        {
          nixos.services.dp2.installGnomeExtension = true;

          homeManager = {
            inputs,
            pkgs,
            ...
          }: {
            dconf.settings."org/gnome/shell".enabled-extensions = [
              inputs.dp2.packages.${pkgs.stdenv.hostPlatform.system}.gnome-shell-extension.extensionUuid
            ];
          };
        }
      ])
    ];

    inventory.nix.binaryCaches."cupboard.supply/t/dp2".publicKeys = [
      "cupboard-dp2-1:nDn8OwRf0co4hkiMvs+FLcwEYCZ+/Pz9QG1tdho1GKQ="
    ];

    nixos = {inputs, ...}: {
      imports = [inputs.dp2.nixosModules.default];

      services.dp2.enable = true;
    };

    migraphx = {
      includes = [features.dp2];

      nixos.services.dp2.executionProviders.migraphx.enable = true;
    };
  };
}
