{
  lib,
  pkgs,
  ...
}: let
  functions = import ./zsh-functions.nix {inherit lib;};
  directory = pkgs.linkFarm "debian-zsh-functions" (lib.mapAttrsToList (name: path: {inherit name path;}) functions);
in {
  debian-zsh-functions =
    pkgs.runCommandLocal "debian-zsh-functions" {
      nativeBuildInputs = [pkgs.zsh];
    } ''
      zsh -f ${./zsh-functions.test.zsh} ${directory}
      touch "$out"
    '';
}
