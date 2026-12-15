{
  callPackage,
  pnpm_10,
}:
(callPackage ../build-support/pnpm-package.nix {}) {
  pname = "pi-integration-tests";
  directory = ./.;
  pnpm = pnpm_10;
  dependencyHash = "sha256-w82tQu3hBASeJlQOSppwoY4zF0m+xkaWNP7hONoIyf4=";
}
