{
  pkgs,
  pkgs-unstable,
  ...
}: {
  home.packages = import ./packages.nix pkgs pkgs-unstable;
}
