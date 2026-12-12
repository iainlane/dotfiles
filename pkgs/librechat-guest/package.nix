{
  callPackage,
  esbuild,
  lib,
  makeWrapper,
  nodejs_24,
  pnpm_10,
}: let
  cli = ../librechat-runtime/packages/cli/src;
  runtime = ../librechat-runtime/packages/runtime/src;
  entry = "bin/librechat-guest.ts";
in
  (callPackage ../build-support/pnpm-package.nix {}) {
    pname = "librechat-guest";
    directory = ./.;
    pnpm = pnpm_10;
    dependencyHash = "sha256-HlEiM2m/g2QuNRa1LLsrBG5VItOE/YyvoStcMh9MBGQ=";
    npmTarball = false;
    src = lib.fileset.toSource {
      root = ../..;
      fileset = lib.fileset.unions [
        ./.
        (cli + "/${entry}")
        (cli + "/adapters/guest.ts")
        (cli + "/application/command-errors.ts")
        (cli + "/application/guest-errors.ts")
        (cli + "/definitions/guest.ts")
        (cli + "/presentation/errors.ts")
        (cli + "/presentation/logging.ts")
        (runtime + "/archive/arguments.ts")
        (runtime + "/guest")
        (runtime + "/http")
        (runtime + "/platform/diagnostics.ts")
        (runtime + "/platform/errors.ts")
        (runtime + "/platform/logging.ts")
        (runtime + "/platform/private-files.ts")
        (runtime + "/platform/processes.ts")
        (runtime + "/platform/redaction.ts")
      ];
    };

    nativeBuildInputs = [esbuild makeWrapper];
    preBuild = "";
    buildPhase = ''
      runHook preBuild
      NODE_PATH="$PWD/node_modules" esbuild ../librechat-runtime/packages/cli/src/${entry} \
        --tsconfig=tsconfig.json --bundle --platform=node --format=esm --target=node24 \
        --outfile=librechat-guest.mjs
      runHook postBuild
    '';
    doCheck = false;
    installPhase = ''
      runHook preInstall
      install -Dm644 librechat-guest.mjs "$out/lib/librechat-guest.mjs"
      makeWrapper ${lib.getExe nodejs_24} "$out/bin/librechat-guest" \
        --add-flags "$out/lib/librechat-guest.mjs"
      runHook postInstall
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      "$out/bin/librechat-guest" guest --help >guest-help
      grep -F 'Start the guest service.' guest-help
      "$out/bin/librechat-guest" archive session search --help >archive-help
      grep -F -- --limit archive-help
      if "$out/bin/librechat-guest" reset-password --password-file /missing; then
        echo 'The guest package accepted a host account command' >&2
        exit 1
      else
        test "$?" -eq 2
      fi

      cat > archive-fixture.mjs <<'EOF'
      import assert from "node:assert/strict";
      globalThis.fetch = async (url, request) => {
        assert.equal(url, "http://10.0.2.102:3194/query");
        assert.equal(request.headers.authorization, "Bearer fixture-token");
        assert.deepEqual(JSON.parse(request.body), [
          "session", "search", "--json", "--limit", "3", "--", "--literal-term",
        ]);
        return Response.json({ sessions: [] });
      };
      EOF
      AGENTSVIEW_BROKER_TOKEN=fixture-token NODE_OPTIONS="--import=$PWD/archive-fixture.mjs" \
        "$out/bin/librechat-guest" archive session search --limit 3 -- --literal-term >result
      test "$(cat result)" = '{"sessions":[]}'
      runHook postInstallCheck
    '';

    meta = {
      description = "LibreChat guest service and conversation archive client";
      license = lib.licenses.mit;
      mainProgram = "librechat-guest";
      platforms = lib.platforms.unix;
    };
  }
