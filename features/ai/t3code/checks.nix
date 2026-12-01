{pkgs, ...}: let
  t3Home = "/home/fixture/config with spaces/t3";
  harnessEnvironment = {
    CLAUDE_CONFIG_DIR = "/home/fixture/config with spaces/claude";
    CODEX_HOME = "/home/fixture/config with spaces/codex";
  };
  probe = pkgs.writeShellScript "t3code-environment-probe" ''
    printf '%s\n' \
      "''${T3CODE_TELEMETRY_ENABLED-unset}" \
      "''${T3CODE_HOME-unset}" \
      "''${CLAUDE_CONFIG_DIR-unset}" \
      "''${CODEX_HOME-unset}" \
      "$@"
  '';
  fixture = pkgs.stdenvNoCC.mkDerivation {
    pname = "t3code-fixture";
    inherit (pkgs.t3code) version meta;
    dontUnpack = true;
    nativeBuildInputs = [pkgs.makeBinaryWrapper];
    installPhase = ''
      mkdir -p "$out/bin" "$out/share/applications" "$out/share/zsh/site-functions"
      makeWrapper ${probe} "$out/bin/t3"
      makeWrapper ${probe} "$out/bin/t3code-desktop"
      mkdir -p "$out/Applications/T3 Code (Alpha).app/Contents/MacOS"
      makeWrapper "$out/bin/t3code-desktop" \
        "$out/Applications/T3 Code (Alpha).app/Contents/MacOS/T3 Code (Alpha)"
      touch "$out/share/applications/t3code.desktop"
      touch "$out/share/zsh/site-functions/_t3"
    '';
  };
  fixturePackage = pkgs.t3code.override {
    t3code-unwrapped = fixture;
    enableCodex = false;
    enableGitHub = false;
    enableGit = false;
    enableResourceMonitor = false;
  };
  configured = desktop:
    import ./package.nix {
      pkgs = pkgs // {t3code = fixturePackage;};
      inherit desktop t3Home harnessEnvironment;
    };
  cli = configured false;
  desktop = configured true;
in {
  t3code-environment = pkgs.runCommand "t3code-environment" {} ''
    printf '%s\n' false '${t3Home}' \
      '${harnessEnvironment.CLAUDE_CONFIG_DIR}' '${harnessEnvironment.CODEX_HOME}' \
      'argument with spaces' --flag > expected-unset
    printf '%s\n' false '${t3Home}' /other/claude /other/codex \
      'argument with spaces' --flag > expected-set
    for program in \
      ${cli}/bin/t3 \
      ${desktop}/bin/t3 \
      ${desktop}/bin/t3code-desktop \
      "${desktop}/Applications/T3 Code (Alpha).app/Contents/MacOS/T3 Code (Alpha)"; do
      env -u T3CODE_TELEMETRY_ENABLED -u T3CODE_HOME -u CLAUDE_CONFIG_DIR -u CODEX_HOME \
        "$program" 'argument with spaces' --flag > actual
      diff -u expected-unset actual
      T3CODE_TELEMETRY_ENABLED=true T3CODE_HOME=/other/t3 \
        CLAUDE_CONFIG_DIR=/other/claude CODEX_HOME=/other/codex \
        "$program" 'argument with spaces' --flag > actual
      diff -u expected-set actual
    done

    test ! -e ${cli}/bin/t3code-desktop
    test ! -e ${cli}/Applications
    test ! -e ${cli}/share/applications
    test -e ${cli}/share/zsh/site-functions/_t3
    test -e ${desktop}/share/applications/t3code.desktop
    touch "$out"
  '';
}
