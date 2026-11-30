_: final: _prev: {
  hermesPythonOverrides = import ./hermes-python/overrides.nix {
    inherit (final) fetchpatch lib stdenv;
  };

  hermesPythonPackages = let
    python = final.hermes-agent.python.override {
      packageOverrides = final.hermesPythonOverrides;
      self = python;
    };
  in
    python.pkgs;
}
