{pkgs-unstable, ...}: let
  rea = import ./runtime.nix {pkgs = pkgs-unstable;};
in {
  servers.rea.stdio = {
    command = "${rea}/bin/rea";
    args = ["mcp"];
  };
}
