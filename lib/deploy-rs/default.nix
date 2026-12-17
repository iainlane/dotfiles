{
  inputs,
  system,
}: let
  pkgs = import inputs.deploy-rs.inputs.nixpkgs {
    inherit system;
    overlays = [inputs.deploy-rs.overlays.default];
  };
in
  pkgs.deploy-rs
