{
  lib,
  rustPlatform,
  fetchFromGitHub,
  updaters,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "wakaru";
  version = "1.20.0";

  src = fetchFromGitHub {
    owner = "pionxzh";
    repo = "wakaru";
    tag = "v${finalAttrs.version}";
    hash = "sha256-FT8N1+RKq5mdV2cnBkEQnd5U7+AkbbbLO2o5tnsjXL8=";
  };

  cargoHash = "sha256-zVh3A1Vc/7capr6sGb9dIkn2a/i2wZENrjVRHwFW/wY=";
  cargoBuildFlags = ["--package" "wakaru-cli"];
  cargoTestFlags = ["--package" "wakaru-cli"];

  passthru.updateScript = updaters.mkNixUpdateUpdater {
    refresh = true;
    attr = "wakaru";
  };

  meta = {
    description = "JavaScript decompiler and bundle splitter";
    homepage = "https://github.com/pionxzh/wakaru";
    license = lib.licenses.asl20;
    mainProgram = "wakaru";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
})
