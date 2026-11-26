{
  fetchurl,
  lib,
  stdenvNoCC,
}: let
  version = "0.6b-v3";
  repository = "handy-computer/parakeet-tdt-0.6b-v3-gguf";
  revision = "d8d8c32cb2017c57e5307767343e97870f8a7f53";
  modelFile = "parakeet-tdt-${version}-Q8_0.gguf";
in
  stdenvNoCC.mkDerivation {
    pname = "parakeet-tdt-gguf";
    inherit version;

    src = fetchurl {
      url = "https://huggingface.co/${repository}/resolve/${revision}/${modelFile}";
      hash = "sha256-WFn3eUTvzY6vojpjUHMZYLK1WyID31HzGWZcgH2ALMc=";
    };

    dontUnpack = true;
    preferLocalBuild = true;

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      ln -s "$src" "$out/${modelFile}"
      runHook postInstall
    '';

    passthru = {
      inherit modelFile;
      maintenance = {
        source = "pin";
        reason = "Voxtype uses the Q8_0 export verified with transcribe.cpp on the Radeon 860M.";
      };
    };

    meta = {
      description = "NVIDIA Parakeet TDT 0.6B v3 speech recognition model, Q8_0 GGUF export";
      homepage = "https://huggingface.co/${repository}";
      license = lib.licenses.cc-by-40;
      platforms = lib.platforms.all;
    };
  }
