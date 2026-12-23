# Project shell construction, and the `programs.projectDirectories` settings
# for those shells. The `project-directories` feature declares the options.
{lib}: {
  mkProjectShell = {
    pkgs,
    def,
    base ? {},
    environment ? {},
  }:
    pkgs.mkShellNoCC (
      base
      // environment
      // {
        packages = (base.packages or []) ++ (def.extraPackages or (_: [])) pkgs;
      }
    );

  mkProjectShells = {
    projects,
    mkShell,
  }: {
    homeManagerModule = {pkgs-unstable, ...}: {
      programs.projectDirectories = {
        enable = true;
        directories =
          lib.mapAttrs' (_: def:
            lib.nameValuePair def.directory (
              {shell = mkShell pkgs-unstable pkgs-unstable.stdenv.hostPlatform def;}
              // lib.optionalAttrs (def ? extraPaths) {inherit (def) extraPaths;}
            ))
          projects;
      };
    };
  };
}
