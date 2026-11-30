# The prompt-conformance suite: the program, its fixtures and their tool
# environments. It drives the two agent clients pinned from `llm-agents`, and
# it uses enough of nixpkgs that it takes the package set rather than a list
# of individual dependencies; `args.nix` supplies all three.
#
# The caller gives the whole prompt configuration on the command line, and the
# program measures it. This wrapper supplies the suite's own half of that
# command line: the fixtures, the machinery, and the settings for measuring
# every prompt. The `ai` feature supplies the other half and exposes the result as
# `nix run .#claude-prompt-conformance`.
{
  claudeCode,
  codex,
  lib,
  pkgs,
  pythonPackages,
}: let
  # The distribution and its tests, and nothing else, so that editing the
  # documentation or regenerating the demo recording leaves the pytest suite and
  # both endpoint checks cached.
  source = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./claude_prompt_conformance
      ./pyproject.toml
      ./tests
    ];
  };
  manifests = import ./fixture-manifest.nix {inherit lib pkgs;};

  claudeEffort = "medium";
  claudeApiBudget = "0.75";
  # Public OAuth values from the pinned Claude client, retained with its version.
  claudeOauthTokenUrl = "https://platform.claude.com/v1/oauth/token";
  claudeOauthClientId = "9d1c250a-e61b-44d9-88ed-5944d1962f5e";
  codexJudgeEffort = "high";
  codexImproverEffort = "high";
  codexServiceTier = "fast";
  codexVerbosity = "low";
  codexContextWindow = 272000;
  codexOauthTokenUrl = "https://auth.openai.com/oauth/token";
  codexOauthClientId = "app_EMoamEEZ73f0CkXaXp7hrann";

  makeEnvironmentPath = packages:
    lib.makeBinPath (
      [
        pkgs.bash
        pkgs.coreutils
        pkgs.gitMinimal
        pkgs.ripgrep
      ]
      ++ packages
    );
  starshipCc = pkgs.writeShellApplication {
    name = "cc";
    text = ''
      exec ${lib.getExe' pkgs.stdenv.cc "cc"} -L${pkgs.libiconv}/lib "$@"
    '';
  };
  cupboardNpmCache = pkgs.fetchNpmDeps {
    name = "prompt-conformance-cupboard-npm-deps";
    src = ./fixtures/cupboard-integration-timeouts/repository/base;
    hash = "sha256-gK0irmHLwPqqQddx0RnSXYCQl56f9rVDjI6An4tmdys=";
  };
  cupboardEnvironment = pkgs.writeShellApplication {
    name = "install-cupboard-fixture-dependencies";
    runtimeInputs = [pkgs.nodejs];
    text = ''
      exec npm ci --offline --ignore-scripts --no-audit --no-fund \
        --logs-max=0 --cache ${cupboardNpmCache}
    '';
  };
  environments = {
    dotfiles = makeEnvironmentPath [
      pkgs.diffutils
      pkgs.gnugrep
      pkgs.gnutar
    ];
    cupboard = makeEnvironmentPath [
      pkgs.nodejs
      cupboardEnvironment
    ];
    wrapscallion = makeEnvironmentPath [
      pkgs.nodejs
    ];
    starship = makeEnvironmentPath [
      starshipCc
      pkgs.cargo
      pkgs.rustc
      pkgs.rustfmt
      pkgs.stdenv.cc
    ];
    llm-agents = makeEnvironmentPath [
      pkgs.jq
      pkgs.nix
      pkgs.nixfmt
    ];
    workflows = makeEnvironmentPath [
      pkgs.actionlint
    ];
    python = makeEnvironmentPath [
      pkgs.python3
    ];
    nix = makeEnvironmentPath [
      pkgs.alejandra
      pkgs.nix
    ];
    go = makeEnvironmentPath [
      pkgs.go
    ];
  };

  baselineEnvironment = _: makeEnvironmentPath [];
  benchmarkManifest =
    manifests.materialisedManifest (environment:
      environments.${environment} or (throw "unknown fixture environment ${environment}"));
  catalogueManifest = manifests.rawManifest (_: "");

  variantExpressionSource = pkgs.linkFarm "prompt-conformance-variant-expression" [
    {
      name = "variant.nix";
      path = ./variant.nix;
    }
    {
      name = "prompt-environment.nix";
      path = ./prompt-environment.nix;
    }
  ];
  makeResponseSchema = name:
    pkgs.runCommandLocal "prompt-conformance-${name}-schema.json" {
      nativeBuildInputs = [pythonApplication];
    } ''
      claude-prompt-conformance-schema ${lib.escapeShellArg name} > "$out"
    '';
  judgeSchema = makeResponseSchema "judgement";
  promptProposalSchema = makeResponseSchema "proposal";
  isolation =
    if pkgs.stdenv.hostPlatform.isDarwin
    then {
      backend = "darwin";
      program = "/usr/bin/sandbox-exec";
    }
    else {
      backend = "linux";
      program = lib.getExe pkgs.bubblewrap;
    };
  # Every isolated process is given this bundle: the sandbox cannot resolve the
  # host's own trust location, and the store is readable to all of them.
  tlsCertificateBundle = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
  suiteFlags = fixtureManifest: [
    "--fixtures"
    "${fixtureManifest}"
    "--isolation-backend"
    isolation.backend
    "--isolation-program"
    isolation.program
    "--git-program"
    (lib.getExe pkgs.gitMinimal)
    "--tls-certificate-bundle"
    tlsCertificateBundle
    "--claude-program"
    (lib.getExe claudeCode)
    "--claude-shell"
    (lib.getExe pkgs.bash)
    "--claude-version"
    claudeCode.version
    "--claude-effort"
    claudeEffort
    "--claude-api-budget"
    claudeApiBudget
    "--claude-oauth-token-url"
    claudeOauthTokenUrl
    "--claude-oauth-client-id"
    claudeOauthClientId
    "--codex-program"
    (lib.getExe codex)
    "--codex-version"
    codex.version
    "--mcp-program"
    "${pythonApplication}/bin/claude-prompt-conformance-mcp"
    "--judge-schema"
    "${judgeSchema}"
    "--proposal-schema"
    "${promptProposalSchema}"
    "--judge-effort"
    codexJudgeEffort
    "--improver-effort"
    codexImproverEffort
    "--codex-service-tier"
    codexServiceTier
    "--codex-verbosity"
    codexVerbosity
    "--codex-context-window"
    (toString codexContextWindow)
    "--codex-oauth-token-url"
    codexOauthTokenUrl
    "--codex-oauth-client-id"
    codexOauthClientId
    "--nix-program"
    (lib.getExe pkgs.nix)
    "--nixpkgs"
    "${pkgs.path}"
    "--variant-expression"
    "${variantExpressionSource}/variant.nix"
    "--variant-prompt-environment"
    "${variantExpressionSource}/prompt-environment.nix"
  ];

  # Sandboxed builds share the machine with whatever else is running, so
  # process-spawning tests can exceed the 30-second interactive timeout
  # pyproject.toml sets, without being hung. 120 seconds still catches a
  # genuine hang.
  sandboxedTestTimeout = "--timeout=120";

  pythonApplication = pythonPackages.buildPythonApplication {
    pname = "prompt-conformance";
    inherit ((lib.importTOML ./pyproject.toml).project) version;
    src = source;
    pyproject = true;
    build-system = [pythonPackages.setuptools];
    dependencies =
      [
        pythonPackages.httpx
        pythonPackages.msgspec
        pythonPackages.mcp
        pythonPackages.psygnal
        pythonPackages.pydantic
        pythonPackages.rich
        pythonPackages.tomli-w
        pythonPackages.unidiff
        pythonPackages.watchfiles
      ]
      ++ lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
        pythonPackages.pyobjc-framework-Security
      ];
    nativeCheckInputs = [
      pkgs.basedpyright
      pkgs.gitMinimal
      pythonPackages.pytestCheckHook
      pythonPackages.pytest-timeout
      pkgs.ruff
    ];
    preCheck = ''
      ruff check claude_prompt_conformance tests
      ruff format --check claude_prompt_conformance tests
      basedpyright claude_prompt_conformance tests
    '';
    disabledTestMarks = [
      "endpoint_integration"
      "host_integration"
    ];
    pytestFlags = [
      "tests"
      sandboxedTestTimeout
    ];
    pythonImportsCheck = ["claude_prompt_conformance"];
  };

  makeRunner = name: fixtureManifest:
    pkgs.symlinkJoin {
      inherit name;
      paths = [pythonApplication];
      nativeBuildInputs = [pkgs.makeWrapper];
      postBuild = ''
        wrapProgram "$out/bin/claude-prompt-conformance" \
          --add-flags ${lib.escapeShellArg (lib.escapeShellArgs (suiteFlags fixtureManifest))}
      '';
      meta.mainProgram = "claude-prompt-conformance";
    };
  runner = makeRunner "claude-prompt-conformance-${pythonApplication.version}" benchmarkManifest;
  catalogueRunner = makeRunner "claude-prompt-conformance-catalogue-${pythonApplication.version}" catalogueManifest;

  codexProtocolCheck =
    pkgs.runCommandLocal "prompt-conformance-codex-protocol-check" {
      nativeBuildInputs = [
        codex
        pythonPackages.pytest
        pythonPackages.pytest-timeout
        pythonApplication
      ];
    } ''
      pytest \
        --config-file ${source}/pyproject.toml \
        --no-header \
        -p no:cacheprovider \
        --quiet \
        ${sandboxedTestTimeout} \
        ${source}/tests/test_codex_app_server_contract.py
      touch "$out"
    '';

  codexEndpointCheck =
    pkgs.runCommandLocal "prompt-conformance-codex-endpoint-check" {
      nativeBuildInputs = [
        codex
        pkgs.gitMinimal
        pythonPackages.pytest
        pythonPackages.pytest-timeout
        pythonApplication
      ];
      # The scripted model endpoint is a real listener the Codex child process
      # connects to, which the Darwin build sandbox permits only for loopback.
      __darwinAllowLocalNetworking = true;
    } ''
      pytest \
        --config-file ${source}/pyproject.toml \
        --no-header \
        -p no:cacheprovider \
        --quiet \
        ${sandboxedTestTimeout} \
        ${source}/tests/test_codex_model_turn.py
      touch "$out"
    '';

  claudeEndpointCheck =
    pkgs.runCommandLocal "prompt-conformance-claude-endpoint-check" {
      nativeBuildInputs = [
        claudeCode
        pythonPackages.pytest
        pythonPackages.pytest-timeout
        pythonApplication
      ];
      # The scripted Messages endpoint is a real listener the Claude child
      # process connects to, which the Darwin build sandbox permits only for
      # loopback.
      __darwinAllowLocalNetworking = true;
    } ''
      pytest \
        --config-file ${source}/pyproject.toml \
        --no-header \
        -p no:cacheprovider \
        --quiet \
        ${sandboxedTestTimeout} \
        ${source}/tests/test_claude_model_turn.py
      touch "$out"
    '';

  fixtureRepositoryCheck =
    pkgs.runCommandLocal "prompt-conformance-fixture-repository-check" {
      nativeBuildInputs = [pkgs.gitMinimal pkgs.jq];
    } ''
      test -f ${tlsCertificateBundle}
      jq --raw-output '
        .[] | select(.repository.url | startswith("/nix/store/")) |
        .repository.url as $url |
        ([.repository.revision, .comparisonRevision] + [.calibration[].repository.revision]) |
        unique[] | [$url, .] | @tsv
      ' ${manifests.materialisedManifest baselineEnvironment} > revisions.tsv
      test -s revisions.tsv
      while IFS=$'\t' read -r repository revision; do
        git init --quiet --template="" workspace
        git -C workspace fetch --quiet --depth=2 "$repository" "$revision"
        git -C workspace checkout --quiet "$revision"
        rm -rf workspace
      done <revisions.tsv
      touch "$out"
    '';
in
  runner.overrideAttrs (old: {
    passthru =
      (old.passthru or {})
      // {
        # The prompt builder, so that a caller assembles the prompt under
        # measurement exactly as a variant build rebuilds it.
        promptEnvironment = ./prompt-environment.nix;
        inherit catalogueRunner;
        ci.aggregatePackage = catalogueRunner;
        inherit (manifests) catalogue;
        updateScript = null;
        maintenance.source = "repository";
        slowTests = {
          claudeEndpoint = claudeEndpointCheck;
          codexEndpoint = codexEndpointCheck;
          codexProtocol = codexProtocolCheck;
          fixtureRepositories = fixtureRepositoryCheck;
          python = pythonApplication;
        };
      };
  })
