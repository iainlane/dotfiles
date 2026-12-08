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
    # NOTE: this hash must match rev exactly. A stale hash does not
    # fail the fetch: a fixed-output fetch is addressed by its hash,
    # so Nix silently substitutes the cached source for the old hash
    # and never fetches rev. That built the 0.47.0-era source labelled
    # 0.50.0 until the Go build caught the go.mod/vendor mismatch.
    hash = "sha256-OfqZZYRxY4FYIp6R58ebuJEYAAyGkpFwj8Vw7EzAm3Q=";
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
