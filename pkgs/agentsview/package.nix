{
  fetchFromGitHub,
  lib,
  upstreamPackage,
}: let
  release = "0.51.0";
  rev = "a9e4db0e10693263e4f72647108a78f7bb9d8375";
  src = fetchFromGitHub {
    owner = "iainlane";
    repo = "agentsview";
    inherit rev;
    # NOTE: this hash must match rev exactly. A stale hash does not
    # fail the fetch: a fixed-output fetch is addressed by its hash,
    # so Nix silently substitutes the cached source for the old hash
    # and never fetches rev. That built the 0.47.0-era source labelled
    # 0.50.0 until the Go build caught the go.mod/vendor mismatch.
    hash = "sha256-cIrgCs5aNVDsjZU8vrAxSkLGOllKQ3rjXJcnFujDqoU=";
  };
in
  assert lib.assertMsg (upstreamPackage.version == release) ''
    llm-agents now provides AgentsView ${upstreamPackage.version}. Review
    iainlane/agentsview's consolidated/v${release}-fixes branch before updating
    pkgs/agentsview to a different release.
  '';
  # The frontend source is bound inside the upstream package, so override
  # the fetcher to build both the frontend and backend from the fork.
    (upstreamPackage.override {
      fetchFromGitHub = _: src;
    }).overrideAttrs (finalAttrs: previous: {
      inherit src;
      version = "${release}-unstable-2026-12-11";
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
            reason = "The fork includes the consolidated fixes for AgentsView ${release}.";
          };
        };
    })
