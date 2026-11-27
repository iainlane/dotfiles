{
  alsa-lib,
  autoPatchelfHook,
  curl,
  dbus,
  fetchurl,
  jq,
  lib,
  stdenv,
  stdenvNoCC,
  systemdLibs,
  updaters,
}: let
  sources = lib.importJSON ./sources.json;
  inherit (stdenv.hostPlatform) isLinux system;
  platforms = {
    "aarch64-darwin" = "darwin_arm64";
    "aarch64-linux" = "linux_arm64";
    "x86_64-linux" = "linux_amd64";
  };
in
  stdenvNoCC.mkDerivation {
    pname = "rustel";
    inherit (sources) version;

    src = fetchurl {
      inherit (sources.platforms.${system}) url hash;
    };
    sourceRoot = ".";
    dontStrip = true;

    nativeBuildInputs = lib.optionals isLinux [autoPatchelfHook];
    buildInputs = lib.optionals isLinux [
      alsa-lib
      dbus
      stdenv.cc.cc.lib
      systemdLibs
    ];

    installPhase = ''
      runHook preInstall
      install -Dm755 rustel "$out/bin/rustel"
      licenseDir="$out/share/licenses/rustel"
      install -Dm644 LICENSE "$licenseDir/LICENSE"
      install -m644 NOTICE.md "$licenseDir/NOTICE.md"
      cp -R crates "$licenseDir/"
      runHook postInstall
    '';

    doInstallCheck = true;
    nativeInstallCheckInputs = [jq];
    installCheckPhase = ''
      runHook preInstallCheck
      export HOME="$TMPDIR"
      "$out/bin/rustel" query -e 'note("c e g").s("sine")' --json |
        jq -e '[.haps[].value] == [{"note":"c","s":"sine"},{"note":"e","s":"sine"},{"note":"g","s":"sine"}]' >/dev/null
      runHook postInstallCheck
    '';

    passthru.updateScript = updaters.mkSourcesUpdater {
      pname = "rustel";
      inherit platforms;
      extraRuntimeInputs = [curl];
      discoverVersion = ''
        tag="$(curl -fsSL https://api.github.com/repos/tzfm/rustel/releases/latest | jq -er .tag_name)"
        version="''${tag#v}"
      '';
      urlTemplate = "https://github.com/tzfm/rustel/releases/download/\${tag}/rustel_\${tag}_\${suffix}.tar.gz";
    };

    meta = {
      description = "Native engine and terminal studio for the Strudel pattern language";
      homepage = "https://rustel.cc/";
      license = lib.licenses.agpl3Plus;
      platforms = builtins.attrNames platforms;
      mainProgram = "rustel";
    };
  }
