{
  callPackage,
  pnpm_10,
}:
(callPackage ../build-support/pnpm-package.nix {}) {
  pname = "pi-integration-tests";
  directory = ./.;
  pnpm = pnpm_10;
  dependencyHash = "sha256-DUh8/ABZsu+h2yAouOho1oaNa3ZKt9bS+OflCTLBMy8=";
}
