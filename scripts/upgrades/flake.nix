{
  inputs.base = {};
  inputs.candidate = {};

  outputs = {
    base,
    candidate,
    ...
  }: let
    system = (import ../../lib/ci.nix).validationSystem;
    inherit (candidate.inputs.nixpkgs) lib;
    checks = (import ../../lib/upgrades.nix {inherit lib;}) {
      base = base.packages.${system};
      candidate = candidate.packages.${system};
      all = base.narHash == candidate.narHash;
    };
  in {
    tests = candidate.inputs.nixpkgs.legacyPackages.${system}.linkFarm "upgrade-tests" checks;
  };
}
