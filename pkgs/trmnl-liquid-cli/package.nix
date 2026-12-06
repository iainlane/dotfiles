{
  lib,
  stdenvNoCC,
  bundlerEnv,
  ruby_4_0,
  makeWrapper,
  callPackage,
  updaters,
  python3,
  bundix,
}: let
  source = lib.importJSON ./source.json;
  gems = bundlerEnv {
    name = "trmnl-liquid-cli-gems";
    ruby = ruby_4_0;
    gemdir = ./.;
  };
in
  stdenvNoCC.mkDerivation {
    pname = "trmnl-liquid-cli";
    version = lib.last (lib.splitString ":" source.image);
    src = ./trmnl-liquid-cli.rb;
    dontUnpack = true;
    nativeBuildInputs = [makeWrapper];
    installPhase = ''
      install -Dm644 "$src" "$out/libexec/trmnl-liquid-cli.rb"
      # The CLI loads its locales from next to the script, so they are
      # installed beside it; without them non-English locales fall back
      # to English with an "unknown locale" warning.
      cp -r ${./locales} "$out/libexec/locales"
      makeWrapper ${gems.wrappedRuby}/bin/ruby "$out/bin/trmnl-liquid-cli" \
        --add-flags "$out/libexec/trmnl-liquid-cli.rb"
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      printf '{{ value | upcase }}' > template.liquid
      printf '{"value":"local"}' > context.json
      test "$("$out/bin/trmnl-liquid-cli" --input template.liquid --context-file context.json)" = LOCAL
      # A German render must not warn about an unknown locale: that would
      # mean the locales were not installed next to the script.
      test "$("$out/bin/trmnl-liquid-cli" --input template.liquid --context-file context.json --locale de 2> locale-stderr.txt)" = LOCAL
      ! grep -q 'unknown locale' locale-stderr.txt
    '';
    passthru = {
      inherit gems;
      extractSource = callPackage ./extract-source.nix {};
      updateScript = updaters.mkScriptUpdater {
        pname = "trmnl-liquid-cli";
        script = ./update.bash;
        extraRuntimeInputs = [python3 bundix];
      };
      tests.updater = updaters.mkPythonUpdaterTest {
        pname = "trmnl-liquid-cli";
        script = ./update.py;
        test = ./test_update.py;
      };
    };
    meta = {
      description = "TRMNL Liquid renderer rebuilt from the published CLI source";
      platforms = lib.platforms.all;
      mainProgram = "trmnl-liquid-cli";
    };
  }
