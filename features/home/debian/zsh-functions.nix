{lib}: let
  inherit (import ../../../lib/discovery.nix {inherit lib;}) fileNames;
  directory = ./zsh-functions;
in
  lib.listToAttrs (map (file: lib.nameValuePair (lib.removeSuffix ".zsh" file) (directory + "/${file}")) (fileNames directory ".zsh"))
