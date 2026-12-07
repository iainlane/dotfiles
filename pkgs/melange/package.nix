# To update: nix run .#update-melange
{
  buildGoLatestModule,
  upstreamPackage,
  updaters,
  lib,
}: let
  version = "0.66.2";
in
  assert lib.assertMsg (lib.versionOlder upstreamPackage.version version) "nixpkgs now provides Melange ${upstreamPackage.version}. Review whether the local version override is still needed.";
    (upstreamPackage.override {
      buildGoModule = buildGoLatestModule;
    }).overrideAttrs (_finalAttrs: prevAttrs: {
      inherit version;
      src = prevAttrs.src.overrideAttrs {outputHash = "sha256-y3g2ufRPIqDzpj65b5Mhr1x09xiE6DxXLQtMMOIWZ4k=";};
      vendorHash = "sha256-N3kHNk/GodGWZjQYws0E65/EzRu6KB99s27Z0YB/4FQ=";

      passthru =
        (prevAttrs.passthru or {})
        // {
          maintenance = {
            source = "release";
            inputs = ["nixpkgs"];
            refresh = true;
            refreshInputs = [];
          };
          updateScript = updaters.mkNixUpdateUpdater {
            refresh = true;
            attr = "melange";
            extraFlags = ["--use-github-releases"];
            unsetEnv = ["GITHUB_TOKEN"];
          };
        };
    })
