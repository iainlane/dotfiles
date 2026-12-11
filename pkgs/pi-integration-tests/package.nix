{
  callPackage,
  pnpm_10,
}:
(callPackage ../build-support/pnpm-package.nix {}) {
  pname = "pi-integration-tests";
  directory = ./.;
  pnpm = pnpm_10;
  dependencyHash = "sha256-zkRPUqWN35riwNcgoUXxDt36bo/K9Dvo6mvGcPt3B1o=";
}
