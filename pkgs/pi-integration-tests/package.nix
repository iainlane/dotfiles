{
  callPackage,
  pnpm_10,
}:
(callPackage ../build-support/pnpm-package.nix {}) {
  pname = "pi-integration-tests";
  directory = ./.;
  pnpm = pnpm_10;
  dependencyHash = "sha256-7+PNwlHKlkk9GMEAawxCHqKCF4N+VJtqAbb6rrHgj7E=";
}
