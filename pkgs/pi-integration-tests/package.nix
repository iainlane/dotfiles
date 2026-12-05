{
  callPackage,
  pnpm_10,
}:
(callPackage ../build-support/pnpm-package.nix {}) {
  pname = "pi-integration-tests";
  directory = ./.;
  pnpm = pnpm_10;
  dependencyHash = "sha256-Q+HO1CdB4q6zCIYsmW5A2TxXna5QGPBlwjApcoUEgeI=";
}
