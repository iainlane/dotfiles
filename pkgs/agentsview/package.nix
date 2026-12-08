{
  fetchFromGitHub,
  fetchNpmDeps,
  lib,
  upstreamPackage,
}: let
  release = "0.50.0";
  rev = "406c0dd485fcf5f440eb71b04f084875f3f8dbae";
  src = fetchFromGitHub {
    owner = "iainlane";
    repo = "agentsview";
    inherit rev;
    hash = "sha256-dq1KB/YdKzdifH5az8h4L7YhBpG3JVhJ11PPkJqzzbY=";
  };
in
  assert lib.assertMsg (upstreamPackage.version == release) ''
    llm-agents now provides AgentsView ${upstreamPackage.version}. Review
    iainlane/agentsview's consolidated/v0.50.0-fixes branch before updating
    pkgs/agentsview to a different release.
  '';
  # The frontend source is bound inside the upstream package, so override
  # the fetcher to build both the frontend and backend from the fork.
    (upstreamPackage.override {
      fetchFromGitHub = _: src;
      # llm-agents pins an npmDepsHash for 0.50.0 that encodes an older
      # frontend lockfile (vitest 5.0.5, not the 5.1.1 in this source),
      # so the frontend build rejects it. This is the hash CI reported
      # for this lockfile.
      fetchNpmDeps = args: fetchNpmDeps (args // { hash = "sha256-ABXFYMTnQ2ltiPKtVTlAkaaB7yNuQyUeRfp3DVN1eAU="; });
    }).overrideAttrs (finalAttrs: previous: {
      inherit src;
      version = "${release}-unstable-2026-12-06";
      ldflags = [
        "-s"
        "-w"
        "-X main.version=${finalAttrs.version}"
        "-X main.commit=${rev}"
        "-X main.buildDate=1970-01-01T00:00:00Z"
      ];
      passthru =
        (previous.passthru or {})
        // {
          updateScript = null;
          maintenance = {
            source = "pin";
            reason = "The fork includes the consolidated fixes for AgentsView 0.50.0.";
          };
        };
    })
