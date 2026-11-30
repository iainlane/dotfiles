{pkgs-unstable, ...}: let
  rea = import ./runtime.nix {pkgs = pkgs-unstable;};
in {
  skills.reverse-engineer-anything.source.path = "${rea}/share/skills/rea/reverse-engineer-anything";
}
