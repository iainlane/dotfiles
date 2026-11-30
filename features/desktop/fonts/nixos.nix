{
  pkgs,
  pkgs-unstable,
  ...
}: {
  fonts.packages = import ./packages.nix pkgs pkgs-unstable;
}
