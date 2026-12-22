{
  callPackage,
  pnpm_10,
}:
(callPackage ../build-support/pnpm-package.nix {}) {
  pname = "pi-integration-tests";
  directory = ./.;
  pnpm = pnpm_10;
  dependencyHash = "sha256-T2wL/HB/au9rxa5mEbh0R5lgLtZlqVxn0t9PGMSWr3U=";
}
