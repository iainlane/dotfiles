{
  upstreamPackage,
  fetchFromGitHub,
}: let
  baseVersion = "0.8.9";
  revision = "bb5e74a3c66c6964c8facc9feef9e771ca19f8ad";
in
  upstreamPackage.overrideAttrs (finalAttrs: previousAttrs: {
    version = "${baseVersion}-unstable-2026-12-23";
    src = fetchFromGitHub {
      owner = "iainlane";
      repo = "LibreChat";
      rev = revision;
      hash = "sha256-NH4rVa+PmAlXPlG0c+/Yx/kbQPcwSR5wHlT7dq+vyj0=";
    };
    npmDepsHash = "sha256-goWUSomWWNvTMuxIcNtP3HhaRTEMtKIZqDRfT+xFzD8=";
    npmDeps = previousAttrs.npmDeps.overrideAttrs {
      name = "librechat-${baseVersion}-npm-deps";
      inherit (finalAttrs) src;
      outputHash = finalAttrs.npmDepsHash;
    };
    preFixup =
      previousAttrs.preFixup
      + ''
        mkdir -p "$out/lib/node_modules/LibreChat/vendor"
        cp -R vendor/code "$out/lib/node_modules/LibreChat/vendor/"
      '';
    passthru =
      previousAttrs.passthru
      // {
        updateScript = null;
        tests = {};
        slowTests = (previousAttrs.passthru.slowTests or {}) // (previousAttrs.passthru.tests or {});
        maintenance = {
          source = "pin";
          reason = "The fork provides the native workspace and code-service integration.";
          retirement = "Return to upstream after the required fork integration is available.";
        };
      };
    meta =
      previousAttrs.meta
      // {
        homepage = "https://github.com/iainlane/LibreChat";
        changelog = "https://github.com/iainlane/LibreChat/compare/v${baseVersion}...${revision}";
      };
  })
