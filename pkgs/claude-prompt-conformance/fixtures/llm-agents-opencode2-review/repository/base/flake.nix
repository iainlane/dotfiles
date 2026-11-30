{
  outputs = _: {
    lib = {
      supportedSystems = ["aarch64-darwin" "aarch64-linux" "x86_64-linux"];
      packagesFor = scope:
        builtins.mapAttrs
        (name: _: scope.callPackage (./packages + "/${name}/package.nix") {})
        (builtins.readDir ./packages);
    };
  };
}
