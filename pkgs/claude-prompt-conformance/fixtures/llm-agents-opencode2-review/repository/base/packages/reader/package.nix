{
  platformSource,
  stdenvNoCC,
  versionCheckHomeHook,
}: let
  source = platformSource {
    hashFile = ./hashes.json;
    urlFor = version: system: "https://releases.example.invalid/reader/${version}/${system}";
  };
in
  stdenvNoCC.mkDerivation {
    pname = "reader";
    inherit (source) version src;
    nativeBuildInputs = [versionCheckHomeHook];
    meta.platforms = source.platforms;
  }
