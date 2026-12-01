{pkgs-unstable, ...}: let
  rea = import ./runtime.nix {pkgs = pkgs-unstable;};
in {
  home.packages = [rea pkgs-unstable.ghidra pkgs-unstable.kuna];
}
