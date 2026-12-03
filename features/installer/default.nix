# The NixOS installers that each NixOS host has: a netboot image and an ISO.
# `flake/installers` declares them as systems in `dotfiles.systems`, and each
# host's installer is an instance with that host's system, channel and host
# name.
{config, ...}: let
  # The modules are imported together, in this order, so that list options
  # such as `nix.settings.trusted-users` keep the installer profile's values
  # first.
  installerModules = profile: [
    ({
      lib,
      nixpkgs,
      ...
    }: let
      profilePath = "${nixpkgs}/nixos/modules/installer/${profile}";
    in {
      # NixOS derives the imports of the installer's own configuration.nix
      # from the paths in the top-level module list. Feature modules reach
      # that list wrapped, so the profile's import is given here, relocated
      # from its path as NixOS does.
      installer.cloneConfigIncludes = [("<nixpkgs/nixos" + lib.removePrefix "${nixpkgs}/nixos" profilePath + ">")];

      imports = [
        profilePath
        ./installer.nix
        config.dotfiles.nix.sharedSubstitutersModule
        ({
          lib,
          systemParameters,
          ...
        }: {
          networking.hostName = systemParameters.hostname;
          system.stateVersion = lib.versions.majorMinor lib.version;
        })
      ];
    })
  ];
in {
  dotfiles.features.installer = {
    netboot.nixos = installerModules "netboot/netboot-minimal.nix";
    iso.nixos = installerModules "cd-dvd/installation-cd-minimal.nix" ++ [{isoImage.makeBiosBootable = false;}];
  };
}
