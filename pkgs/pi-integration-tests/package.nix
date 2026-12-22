{
  callPackage,
  pnpm_10,
}:
(callPackage ../build-support/pnpm-package.nix {}) {
  pname = "pi-integration-tests";
  directory = ./.;
  pnpm = pnpm_10;
  dependencyHash = "sha256-e6s+/f2G+dPd9grlsLS7Ji6gLADJdmeTa/mGAqoEkDM=";
}
