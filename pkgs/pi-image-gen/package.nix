# To update: nix run .#update-pi-image-gen
{
  bun,
  callPackage,
  lib,
  stdenv,
}:
(callPackage ../build-support/pi-extension.nix {
  npmName = "@abhishek944/pi-image-gen";
  source = ./source.json;
  npmRoot = ./npm-deps;

  # sharp distributes libvips and its native addon through optional
  # dependencies.
  omitOptional = false;

  description = "Image generation, editing and search for Pi";
}).overrideAttrs (previous: {
  # Patch only the addon. autoPatchelfHook would also patch libvips-cpp, and
  # sharp segfaults on load once patchelf has modified that library. The addon
  # loads libstdc++ before libvips-cpp needs it.
  postFixup = lib.optionalString stdenv.hostPlatform.isLinux ''
    for addon in "$out/${previous.passthru.packageRoot}"/node_modules/@img/sharp-*/lib/*.node; do
      patchelf --add-rpath ${lib.makeLibraryPath [stdenv.cc.cc.lib]} "$addon"
    done
  '';

  # Pi runs extensions in Bun, which does not load libstdc++. Node does, so a
  # check under Node passes even when the addon cannot find libstdc++.
  nativeInstallCheckInputs = [bun];
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    bun -e 'require(process.argv[1])' "$out/${previous.passthru.packageRoot}/node_modules/sharp"
    runHook postInstallCheck
  '';
})
