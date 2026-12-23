{
  callPackage,
  pnpm_10,
}:
(callPackage ../build-support/pnpm-package.nix {}) {
  pname = "pi-integration-tests";
  directory = ./.;
  pnpm = pnpm_10;
  dependencyHash = "sha256-nQ55dAVoENkjnJi7rJfvf7XrDNYN4BdSCZg3J20RjDI=";
}
