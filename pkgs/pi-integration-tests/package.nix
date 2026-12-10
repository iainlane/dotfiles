{
  callPackage,
  pnpm_10,
}:
(callPackage ../build-support/pnpm-package.nix {}) {
  pname = "pi-integration-tests";
  directory = ./.;
  pnpm = pnpm_10;
  dependencyHash = "sha256-EXBKZ+EW43Ux+xvtR6bzHEysjjqDZd0yZFSj7q6ZsDk=";
}
