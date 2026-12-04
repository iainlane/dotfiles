{
  callPackage,
  pnpm_10,
}:
(callPackage ../build-support/pnpm-package.nix {}) {
  pname = "pi-integration-tests";
  directory = ./.;
  pnpm = pnpm_10;
  dependencyHash = "sha256-SAM2aNE7SLfc+AdjRehmZvnPJrdhA5hlX3c7Ri3t5b8=";
}
