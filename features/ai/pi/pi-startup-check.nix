{modelCatalog}: {
  inputs,
  pkgs,
  system,
  ...
}: let
  inherit (pkgs) lib;
  testSupport = pkgs.pi-integration-tests;
  testRoot = "${testSupport}/${testSupport.packageRoot}/dist";
  mcpServers = lib.genAttrs ["context7" "cloudflare-docs" "nixos" "exa"] (server: {
    command = "${pkgs.nodejs}/bin/node";
    args = ["${testRoot}/mcp-fixture.js" server];
  });
  piArgs = {
    inherit pkgs inputs system modelCatalog;
    pkgs-unstable = pkgs;
    mcpServersFor = _: mcpServers;
    lib = lib // {inherit (inputs.home-manager.lib) hm;};
    config = {
      catppuccin = {
        accent = "blue";
        flavor = "mocha";
      };
      dotfiles.ai = {
        proseLint.enable = true;
        pi.openaiApiKeyFile = null;
      };
    };
    defaultModels = modelCatalog.defaults;
    instructions.concatenated = "Pi profile fixture instructions.";
  };
  piConfig = (import ./home-manager.nix piArgs).config;
  permissionConfigPath = ".pi/agent/extensions/pi-permission-system/config.json";
  permissionActivation = piConfig.home.activation.piPermissionConfig;
  permissionConfigActivation = pkgs.writeText "pi-permission-config-activation.bash" ''
    set -euo pipefail
    run() {
      if [[ "''${DRY_RUN:-0}" == 1 ]]; then
        return
      fi
      "$@"
    }
    ${permissionActivation.data}
  '';
  permissionDefaults = {
    authorizerChain = ["auto-review"];
    permission = {
      "*" = "allow";
      bash = "ask";
    };
  };
  runtimeSettings = {
    debugLog = true;
    permissionReviewLog = false;
    futureSetting = "preserved";
  };
  runtimeConfig = pkgs.writeText "pi-permission-runtime.json" (builtins.toJSON ({
      yoloMode = true;
      authorizerChain = ["other-reviewer"];
      permission = {
        "*" = "ask";
        write = "deny";
      };
    }
    // runtimeSettings));
  previousPermissionGeneration = pkgs.runCommand "previous-pi-permission-generation" {} ''
    mkdir -p "$out/home-files/.pi/agent/extensions/pi-permission-system"
    cp ${runtimeConfig} "$out/home-files/${permissionConfigPath}"
  '';
  bundleArgs = {
    inherit pkgs inputs modelCatalog;
    inherit (piArgs) defaultModels instructions;
    inherit (piArgs.config.catppuccin) accent;
    inherit mcpServers;
    proseLintEnabled = true;
  };
  bundle = import ./bundle.nix bundleArgs;
  promptConfig =
    (import ./bundle.nix (bundleArgs
      // {
        modelCatalog = {
          openai.sol = "gpt-test-sol";
          openrouter.sol = "~openai/gpt-test-sol-latest";
        };
      })).normalFiles;
  prompts =
    lib.mapAttrs (_: file: file.text)
    (lib.filterAttrs (path: _: lib.hasPrefix ".pi/agent/prompts/" path) promptConfig.home.file);
  expectedCommands = pkgs.writeText "expected-prompt-commands.json" (builtins.toJSON (
    lib.mapAttrsToList (path: _: {
      name = lib.removeSuffix ".md" (baseNameOf path);
      source = "extension";
    })
    prompts
    ++ [
      {
        name = "anthropic-auth:status";
        source = "extension";
      }
      {
        name = "plain-fixture";
        source = "prompt";
      }
    ]
  ));
  plainPrompt = pkgs.writeText "plain-fixture.md" ''
    ---
    description: Plain prompt fixture
    ---
    A plain prompt.
  '';
  settings = builtins.fromJSON (builtins.unsafeDiscardStringContext piConfig.home.file.".pi/agent/settings.json".text);
  webSearchSettings = builtins.fromJSON piConfig.home.file.".pi/agent/web-search.json".text;
  pi = builtins.head piConfig.home.packages;
  openaiAuth = pkgs.writeText "pi-test-auth.json" (builtins.toJSON {
    openai = {
      type = "oauth";
      access = "fixture";
      refresh = "fixture";
      expires = 4102444800000;
      clientId = "fixture";
      scopes = ["chatgpt.tokens.use.direct"];
    };
  });
  # Pi's HOST_PROVIDED_EXTENSION_PACKAGES. An installed copy of one of these
  # modules can bypass Pi's extension loader.
  hostProvidedModules = [
    "@earendil-works/pi-agent-core"
    "@earendil-works/pi-ai"
    "@earendil-works/pi-coding-agent"
    "@earendil-works/pi-tui"
    "@mariozechner/pi-agent-core"
    "@mariozechner/pi-ai"
    "@mariozechner/pi-coding-agent"
    "@mariozechner/pi-tui"
    "@sinclair/typebox"
    "typebox"
  ];
  allHomeFiles = piConfig.home.file // lib.mapAttrs' (path: file: lib.nameValuePair ".config/${path}" file) piConfig.xdg.configFile;
  installHomeFiles = lib.concatStringsSep "\n" (lib.mapAttrsToList (path: file:
      if file.recursive or false
      then ''
        mkdir -p "$HOME/"${lib.escapeShellArg path}
        ${pkgs.lndir}/bin/lndir -silent -ignorelinks ${file.source} "$HOME/"${lib.escapeShellArg path}
      ''
      else ''
        mkdir -p "$HOME/"${lib.escapeShellArg (dirOf path)}
        ln -s ${file.source or (pkgs.writeText (baseNameOf path) file.text)} "$HOME/"${lib.escapeShellArg path}
      '')
    allHomeFiles);
  webAccessRoot = "${pkgs.pi-web-access}/${pkgs.pi-web-access.packageRoot}";
  subagentsRoot = "${pkgs.pi-subagents}/${pkgs.pi-subagents.packageRoot}";
  roleProbe = pkgs.writeText "pi-role-probe.ts" ''
    import assert from "node:assert/strict";
    import { writeFileSync } from "node:fs";
    import { pathToFileURL } from "node:url";
    import { discoverAgents } from "${subagentsRoot}/src/agents/agents.ts";
    import { resolveCurrentSubagentCapabilityCeiling } from "${subagentsRoot}/src/api/capability-ceiling.ts";
    import { resolvePiLaunchToolPlan } from "${subagentsRoot}/src/api/child-tool-plan.ts";

    export default function (pi) {
      pi.registerCommand("dotfiles-integration-check", {handler: async (_args, ctx) => {
        const ceiling = resolveCurrentSubagentCapabilityCeiling(ctx.sessionManager.getSessionId());
        assert.deepStrictEqual(ceiling.allowedAgents, ["planning-explore", "planning-plan"]);
        const launch = resolvePiLaunchToolPlan({agentName: "planning-explore", cwd: ctx.cwd, tools: ["read", "write", "bash"], capabilityCeiling: ceiling});
        assert.equal(ceiling.allowedTools, undefined);
        assert.deepStrictEqual(launch.effectiveToolAllowlist, ["read", "write", "bash"]);
        assert.deepStrictEqual(Object.keys(${piConfig.home.file.".pi/agent/planning.json".text}), ["researchExtensions"]);
        const planningTools = [
          "read", "bash", "grep", "find", "ls", "codemode", "ask_user", "submit_plan", "enter_plan_mode",
          "ast_grep_search", "ast_grep_outline", "ast_grep_replace", "lsp_navigation", "todo", "web_search", "fetch_content",
          "get_search_content", "source_check",
        ].sort();
        assert.deepStrictEqual(pi.getActiveTools().filter(name => planningTools.includes(name)).sort(), planningTools);
        assert.ok(pi.getCommands().some(command => command.name === "footer"));
        assert.ok(pi.getCommands().some(command => command.name === "pr"));
        assert.ok(pi.getCommands().some(command => command.name === "ultrafast"));
        assert.ok(pi.getCommands().some(command => command.name === "permission-auto-review"));
        assert.ok(pi.getCommands().some(command => command.name === "auto-stats"));
        assert.ok(pi.getAllTools().some(tool => tool.name === "request_manual_approval"));
        assert.ok(!pi.getAllTools().some(tool => ["apply_patch", "planning_research"].includes(tool.name)));
        assert.equal(pi.getAllTools().find(tool => tool.name === "submit_plan")?.exposure, "model-only");
        for (const name of ["subagent", "subagent_agents", "subagent_status", "subagent_steer", "subagent_resume", "subagent_stop", "subagent_wait", "subagent_reply", "subagent_workflow", "contact_supervisor"]) {
          assert.ok(pi.getAllTools().some(tool => tool.name === name), name);
        }
        for (const name of ["subagents_enable", "bg_wait", "subagent_supervisor"]) {
          assert.ok(!pi.getAllTools().some(tool => tool.name === name), name);
        }
        const roles = provider => discoverAgents(process.cwd(), "user", provider, { globalNpmRoot: null }).agents
          .filter(agent => ["reviewer", "researcher"].includes(agent.name))
          .map(({ name, model, thinking, tools, subagentOnlyExtensions }) => ({ name, model, thinking, tools, subagentOnlyExtensions }))
          .sort((a, b) => a.name.localeCompare(b.name));
        const expected = [
          {
            name: "researcher",
            model: "openai/${modelCatalog.openai.sol}",
            thinking: "medium",
            tools: ["read", "write", "web_search", "fetch_content", "get_search_content", "source_check", "codemode"],
            subagentOnlyExtensions: ["${pkgs.pi-web-access}/${pkgs.pi-web-access.packageRoot}"],
          },
          {
            name: "reviewer",
            model: "openai/${modelCatalog.openai.sol}",
            thinking: "high",
            tools: ["read", "grep", "find", "ls", "watchdog_diff", "contact_supervisor"],
            subagentOnlyExtensions: undefined,
          },
        ];
        assert.deepStrictEqual(roles("openai"), expected);
        assert.deepStrictEqual(roles("anthropic"), expected.map(role => ({ ...role, model: undefined })));
        const expectedMcp = ["mcp__context7__resolve_library_id", "mcp__context7__query_docs", "mcp__cloudflare_docs__search_cloudflare_documentation", "mcp__nixos__nix", "mcp__nixos__nix_versions", "mcp__exa__web_search_exa", "mcp__exa__web_fetch_exa"].sort();
        while (expectedMcp.some(name => !pi.getAllTools().some(tool => tool.name === name))) await new Promise(resolve => setTimeout(resolve, 25));
        assert.deepStrictEqual(pi.getAllTools().map(tool => tool.name).filter(name => expectedMcp.includes(name)).sort(), expectedMcp);
        for (const helper of ["typescript-language-server", "ffmpeg", "yt-dlp"]) {
          const result = await pi.exec("${pkgs.bash}/bin/bash", ["-c", 'command -v "$1"', "fixture", helper]);
          assert.equal(result.code, 0, result.stderr);
          assert.match(result.stdout, /^\/nix\/store\//);
        }
        writeFileSync("yt-dlp-fixture.mp4", "fixture");
        const download = await pi.exec("yt-dlp", [
          "--ignore-config", "--verbose", "--enable-file-urls", "--simulate",
          "--print", "id", pathToFileURL("yt-dlp-fixture.mp4").href,
        ]);
        assert.deepStrictEqual({ status: download.code, id: download.stdout.trim() }, {
          status: 0, id: "yt-dlp-fixture",
        }, download.stderr);
        assert.match(download.stderr, /^\[debug\] JS runtimes: node-24\./m);
        writeFileSync("role-probe-ok", "");
      }});
    }
  '';
  profileProbe = pkgs.writeText "pi-profile-probe.ts" ''
    import profileContracts from "${testRoot}/profile-contracts.js";
    import { createDefaultChildSessionFactory } from "${subagentsRoot}/src/runs/shared/child-session.ts";

    export default function (pi) {
      profileContracts(pi, createDefaultChildSessionFactory);
    }
  '';
  liveModelsProbe = pkgs.writeText "pi-live-models-probe.ts" ''
    import assert from "node:assert/strict";
    import { writeFileSync } from "node:fs";

    export default function (pi) {
      pi.on("session_start", async (_, ctx) => {
        const originalFetch = globalThis.fetch;
        const requests = [];
        const alias = {
          type: "chat",
          id: "~openai/gpt-test-sol-latest",
          name: "Sol Latest",
          provider: "openrouter",
          api: "openai-completions",
          baseUrl: "https://openrouter.ai/api/v1",
          reasoning: false,
          input: ["text"],
          contextWindow: 128000,
          maxTokens: 4096,
          cost: { input: 1, output: 2, cacheRead: 0, cacheWrite: 0 },
        };
        const image = {
          type: "image",
          id: alias.id,
          name: "Sol Image",
          provider: alias.provider,
          api: "openrouter-chat-images",
          baseUrl: alias.baseUrl,
          input: ["image", "text"],
          output: ["image"],
          cost: alias.cost,
        };
        const classifier = {
          type: "classifier",
          id: alias.id,
          name: "Sol Classifier",
          provider: alias.provider,
          api: "typesafe-system-one",
          baseUrl: alias.baseUrl,
          input: ["text"],
          contextWindow: 8192,
          cost: alias.cost,
        };
        const checkVariants = () => {
          for (const variant of [image, classifier]) {
            assert.deepStrictEqual(ctx.modelRegistry.findOfType(variant.type, "openrouter", alias.id), {
              ...variant, headers: undefined,
            });
          }
        };
        globalThis.fetch = async (url, options) => {
          const address = String(url);
          requests.push(address);
          if (address.startsWith("https://pi.dev/api/models/providers/openrouter")) {
            return Response.json([alias, image, classifier], { headers: { "last-modified": "Fri, 01 Jan 2100 00:00:00 GMT" } });
          }
          if (address === "https://openrouter.ai/api/v1/models/user") {
            return new Response(null, { status: 404 });
          }
          assert.equal(address, "https://openrouter.ai/api/v1/models");
          assert.equal(options.headers.Authorization, "Bearer openrouter-fixture");
          return Response.json({ data: [{
            id: "deepseek/deepseek-v4.1-flash-1017",
            name: "DeepSeek: DeepSeek V4.1 Flash 1017",
            context_length: 1048576,
            architecture: { input_modalities: ["text", "image"], output_modalities: ["text"] },
            top_provider: { max_completion_tokens: 393216 },
            pricing: { prompt: "0.00000015", completion: "0.0000006", input_cache_read: "0.000000003" },
            reasoning: { mandatory: false, supported_efforts: ["max", "high", "low", "none"] },
          }] });
        };

        try {
          const offline = await ctx.modelRegistry.refresh({ providers: ["openrouter"], allowNetwork: false });
          assert.deepStrictEqual([...offline.errors], []);
          assert.deepStrictEqual(requests, []);

          const result = await ctx.modelRegistry.refresh({ providers: ["openrouter"], allowNetwork: true, force: true });
          assert.deepStrictEqual([...result.errors], []);
          assert.ok(requests.includes("https://openrouter.ai/api/v1/models"));
          checkVariants();
          const { type, ...aliasConfig } = alias;
          assert.deepStrictEqual(ctx.modelRegistry.find("openrouter", alias.id), {
            ...aliasConfig, headers: undefined, ctxSource: "static", maxSource: "static",
          });
          const model = ctx.modelRegistry.find("openrouter", "deepseek/deepseek-v4.1-flash-1017");
          assert.deepStrictEqual(model, {
            id: "deepseek/deepseek-v4.1-flash-1017",
            name: "DeepSeek: DeepSeek V4.1 Flash 1017",
            provider: "openrouter",
            api: "openai-completions",
            baseUrl: "https://openrouter.ai/api/v1",
            reasoning: true,
            input: ["text", "image"],
            contextWindow: 1048576,
            maxTokens: 393216,
            headers: undefined,
            ctxSource: "live",
            maxSource: "live",
            cost: { input: 0.15, output: 0.6, cacheRead: 0.003, cacheWrite: 0 },
            thinkingLevelMap: { off: "none", minimal: null, low: "low", medium: null, high: "high", xhigh: null, max: "max" },
            compat: {
              supportsDeveloperRole: false,
              thinkingFormat: "openrouter",
              supportsStrictMode: true,
              sendSessionAffinityHeaders: true,
              requiresReasoningContentOnAssistantMessages: true,
            },
          });
          requests.length = 0;
          const restored = await ctx.modelRegistry.refresh({ providers: ["openrouter"], allowNetwork: false });
          assert.deepStrictEqual([...restored.errors], []);
          assert.deepStrictEqual(requests, []);
          assert.deepStrictEqual(ctx.modelRegistry.find("openrouter", model.id), model);
          checkVariants();
          writeFileSync("live-models-probe-ok", "");
        } finally {
          globalThis.fetch = originalFetch;
        }
      });
    }
  '';
  startupProbe = pkgs.writeText "pi-startup-probe.ts" ''
    import assert from "node:assert/strict";
    import { writeFileSync } from "node:fs";
    import { parseFrontmatter } from "@earendil-works/pi-coding-agent";
    import { findModelWithProviderRouting } from "${webAccessRoot}/summary-model-scope.ts";

    export default function () {
      const prompts = ${builtins.toJSON prompts};
      assert.notDeepStrictEqual(prompts, {});
      const actual = Object.fromEntries(Object.entries(prompts).map(([path, text]) => [
        path, parseFrontmatter(text).frontmatter.model,
      ]));
      const expected = Object.fromEntries(Object.keys(prompts).map(path => [
        path, "gpt-test-sol, openrouter/~openai/gpt-test-sol-latest",
      ]));
      assert.deepStrictEqual(actual, expected);

      const routedSol = {
        provider: "openrouter",
        id: "openai/${modelCatalog.openai.sol}",
      };
      assert.deepStrictEqual(
        findModelWithProviderRouting({
          find: () => undefined,
          getAvailable: () => [routedSol],
        }, "openai", "${modelCatalog.openai.sol}"),
        routedSol,
      );
      writeFileSync("startup-probe-ok", "");
    }
  '';
  testSettings = pkgs.writeText "pi-test-settings.json" (builtins.toJSON {
    prompts = settings.prompts or [];
  });
  startupExtensions = [
    startupProbe
    "${pkgs.pi-anthropic-auth}/${pkgs.pi-anthropic-auth.packageRoot}"
    "${pkgs.pi-prompt-template-model}/${pkgs.pi-prompt-template-model.packageRoot}"
  ];
  modelIds = [
    "claude-fable-test"
    "claude-opus-test"
    "claude-sonnet-test"
    "claude-haiku-test"
    "gpt-test"
  ];
  modelsFile = prefix:
    pkgs.writeText "pi-test-models.json" (builtins.toJSON {
      providers.fixture = {
        baseUrl = "http://127.0.0.1:1/v1";
        api = "openai-completions";
        apiKey = "fixture";
        models = map (id: {id = prefix + id;}) modelIds;
      };
    });
in {
  pi-permission-config =
    pkgs.runCommandLocal "pi-permission-config" {
      nativeBuildInputs = [pkgs.bash pkgs.coreutils pkgs.jq];
    } ''
      test ${lib.boolToString (builtins.hasAttr permissionConfigPath piConfig.home.file)} = false
      test ${lib.boolToString (lib.elem "linkGeneration" permissionActivation.after)} = true
      bash ${./permission-config-check.bash} \
        ${permissionConfigActivation} \
        ${pkgs.writeText "pi-permission-defaults.json" (builtins.toJSON permissionDefaults)} \
        ${runtimeConfig} \
        ${pkgs.writeText "pi-permission-merged.json" (builtins.toJSON (permissionDefaults // runtimeSettings))} \
        ${previousPermissionGeneration}
      touch "$out"
    '';

  pi-openai-context-profile = pkgs.runCommandLocal "pi-openai-context-profile" {} ''
    export HOME="$TMPDIR/openai-home"
    export PI_CODING_AGENT_DIR="$HOME/.pi/agent"
    export PI_OFFLINE=1
    ${installHomeFiles}
    install -m600 ${openaiAuth} "$PI_CODING_AGENT_DIR/auth.json"
    if ! ${pkgs.nodejs_24}/bin/node ${testRoot}/openai-context-profile-check.js ${lib.getExe pi} ${lib.escapeShellArg modelCatalog.openai.sol} "$PI_CODING_AGENT_DIR" >responses.jsonl 2>errors.txt \
      || [[ -s errors.txt ]]; then
      cat errors.txt responses.jsonl >&2
      exit 1
    fi
    touch "$out"
  '';

  pi-startup = pkgs.runCommandLocal "pi-startup" {nativeBuildInputs = [pkgs.gitMinimal];} ''
    export HOME="$TMPDIR/home"
    export PI_CODING_AGENT_DIR="$HOME/.pi/agent"
    export PI_OFFLINE=1
    check_startup_errors() {
      grep -Fvx '[pi-permission-auto-review] the reviewer cannot investigate local state: no tool route provides review copies' "$1" >unexpected-errors.txt || true
      test ! -s unexpected-errors.txt
    }
    check_auto_approve() {
      ${lib.getExe pkgs.jq} --exit-status --slurp '
        any(.[]; .type == "extension_ui_request" and .method == "setStatus"
          and .statusKey == "pi-permission-system" and .statusText == "auto-approve")
      ' "$1" >/dev/null || { cat "$1" >&2; return 1; }
    }
    mkdir -p "$PI_CODING_AGENT_DIR"
    cp ${testSettings} "$PI_CODING_AGENT_DIR/settings.json"
    cp ${pkgs.writeText "web-search.json" (builtins.toJSON webSearchSettings)} "$PI_CODING_AGENT_DIR/web-search.json"
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList (path: text: ''
        install -Dm644 ${pkgs.writeText (baseNameOf path) text} "$HOME/"${lib.escapeShellArg path}
      '')
      prompts)}
    install -Dm644 ${plainPrompt} "$PI_CODING_AGENT_DIR/prompts/plain-fixture.md"
    ${pkgs.jq}/bin/jq --sort-keys 'sort_by(.name)' ${expectedCommands} >expected-commands.json
    test ${lib.escapeShellArg settings.defaultProvider} = openai
    test ${lib.escapeShellArg webSearchSettings.fetch.answerProvider} = openai
    test ${lib.escapeShellArg webSearchSettings.fetch.answerModel} = ${lib.escapeShellArg modelCatalog.openai.sol}

    for models in ${modelsFile ""} ${modelsFile "vendor/"}; do
      rm -f startup-probe-ok
      install -m644 "$models" "$PI_CODING_AGENT_DIR/models.json"
      if ! ${pkgs.nodejs}/bin/node ${testRoot}/rpc-query.js ${lib.getExe pkgs.pi} '[{"type":"get_state"},{"type":"get_commands"}]' \
        --no-session --no-extensions ${lib.concatMapStringsSep " " (extension: "-e ${extension}") startupExtensions} >responses.jsonl 2>errors.txt; then
        cat errors.txt responses.jsonl >&2
        exit 1
      fi
      if [[ -s errors.txt || ! -f startup-probe-ok ]]; then
        cat errors.txt responses.jsonl >&2
        exit 1
      fi
      ${pkgs.jq}/bin/jq --exit-status --slurp '
        [.[] | select(.command == "get_state")
          | .type == "response" and .success and .data.model.provider == "fixture"] == [true]
      ' responses.jsonl >/dev/null || { cat responses.jsonl >&2; exit 1; }
      ${pkgs.jq}/bin/jq --slurp --sort-keys --slurpfile expected ${expectedCommands} '
        ($expected[0] | map(.name)) as $names
        | [.[] | select(.command == "get_commands") | .data.commands[]
          | select(.name as $name | $names | index($name))
          | {name, source}]
        | sort_by(.name)
      ' responses.jsonl >commands.json
      diff -u expected-commands.json commands.json
    done

    export HOME="$TMPDIR/configured-home"
    export PI_CODING_AGENT_DIR="$HOME/.pi/agent"
    ${installHomeFiles}
    bash ${permissionConfigActivation}

    mkdir -p "$HOME/.agents"
    ln -s ${bundle.collections.skills} "$HOME/.agents/skills"
    install -m600 ${openaiAuth} "$PI_CODING_AGENT_DIR/auth.json"
    ${pkgs.jq}/bin/jq '.openrouter = {type: "api_key", key: "openrouter-fixture"}' \
      "$PI_CODING_AGENT_DIR/auth.json" >auth.json
    mv auth.json "$PI_CODING_AGENT_DIR/auth.json"
    find -L "$PI_CODING_AGENT_DIR/packages" "$PI_CODING_AGENT_DIR/extensions" "$PI_CODING_AGENT_DIR/managed-extensions" \( ${lib.concatMapStringsSep " -o " (module: "-path ${lib.escapeShellArg "*/node_modules/${module}"}") hostProvidedModules} \) -print >host-provided-copies.txt
    if [[ -s host-provided-copies.txt ]]; then
      cat host-provided-copies.txt >&2
      exit 1
    fi
    if ! ${pkgs.nodejs}/bin/node ${testRoot}/rpc-command.js ${lib.getExe pi} dotfiles-integration-check --plan -e ${roleProbe} -e ${liveModelsProbe} >responses.jsonl 2>errors.txt; then
      cat errors.txt responses.jsonl >&2
      exit 1
    fi
    grep -Fvx '[pi-permission-auto-review] the reviewer cannot investigate local state: no tool route provides review copies' errors.txt >unexpected-errors.txt || true
    if [[ -s unexpected-errors.txt || ! -f role-probe-ok || ! -f live-models-probe-ok ]]; then
      cat errors.txt responses.jsonl >&2
      exit 1
    fi
    check_auto_approve responses.jsonl
    ${pkgs.jq}/bin/jq --exit-status --slurp '
      [.[] | select(.command == "get_state" and .id == "state") | .data.model | "\(.provider)/\(.id)"]
        == ["openai/${modelCatalog.defaults.openai}"]
    ' responses.jsonl >/dev/null || { cat responses.jsonl >&2; exit 1; }

    export PI_NOTIFY_ROOT=${pkgs.pi-notify}/${pkgs.pi-notify.packageRoot}
    export PI_SIMPLIFY_ROOT=${pkgs.pi-simplify}/${pkgs.pi-simplify.packageRoot}
    export PI_PRETTY_ROOT=${pkgs.pi-pretty}/${pkgs.pi-pretty.packageRoot}
    if ! ${pkgs.nodejs}/bin/node ${testRoot}/rpc-command.js ${lib.getExe pi} dotfiles-runtime-contracts --offline --no-extensions --no-skills --no-mcp --no-prompt-templates -e ${testRoot}/runtime-contracts.js >contracts.jsonl 2>contracts-errors.txt \
      || [[ ! -f runtime-contracts-ok || -s contracts-errors.txt ]]; then
      cat contracts-errors.txt contracts.jsonl >&2
      exit 1
    fi

    ${pkgs.nodejs}/bin/node ${testRoot}/lsp-check.js ${pkgs.pi-lens}/${pkgs.pi-lens.packageRoot} "$HOME/.pi-lens/config.json"

    export HOME="$TMPDIR/permission-home"
    export PI_CODING_AGENT_DIR="$HOME/.pi/agent"
    bash ${permissionConfigActivation}
    install -m600 ${modelsFile ""} "$PI_CODING_AGENT_DIR/models.json"
    export PI_AUTO_REVIEW_ROOT=${pkgs.pi-permission-auto-review}/${pkgs.pi-permission-auto-review.packageRoot}
    export PI_PERMISSIONS_ROOT=${pkgs.pi-permission-system}/${pkgs.pi-permission-system.packageRoot}
    if ! ${pkgs.nodejs}/bin/node ${testRoot}/rpc-command.js ${lib.getExe pi} dotfiles-permission-contracts --offline --provider fixture --model gpt-test --no-extensions --no-skills --no-mcp --no-prompt-templates -e ${testRoot}/permission-contracts.js >permissions.jsonl 2>permissions-errors.txt; then
      cat permissions-errors.txt permissions.jsonl >&2
      exit 1
    fi
    test -f permission-contracts-ok || { cat permissions-errors.txt permissions.jsonl >&2; exit 1; }
    grep -Fvx '[pi-permission-auto-review] the reviewer cannot investigate local state: no tool route provides review copies' permissions-errors.txt >unexpected-errors.txt || true
    test ! -s unexpected-errors.txt || { cat permissions-errors.txt >&2; exit 1; }

    export OPENROUTER_API_KEY=openrouter-fixture
    for profile in clean installed; do
      if [[ "$profile" == clean ]]; then
        export HOME="$TMPDIR/clean-app-home"
      else
        export HOME="$TMPDIR/configured-home"
      fi
      export PI_CODING_AGENT_DIR="$HOME/.pi/agent"
      mkdir -p "$PI_CODING_AGENT_DIR" "$TMPDIR/app-$profile"
      install -m600 ${modelsFile ""} "$PI_CODING_AGENT_DIR/models.json"
      cd "$TMPDIR/app-$profile"
      if [[ -f "$PI_CODING_AGENT_DIR/auth.json" ]]; then
        cp "$PI_CODING_AGENT_DIR/auth.json" source-auth.json
      fi
      if ! ${pkgs.nodejs}/bin/node ${testRoot}/rpc-command.js ${lib.getExe bundle.app} dotfiles-integration-check --provider fixture --model gpt-test --plan -e ${roleProbe} -e ${liveModelsProbe} >responses.jsonl 2>errors.txt; then
        cat errors.txt responses.jsonl >&2
        exit 1
      fi
      check_startup_errors errors.txt && test -f role-probe-ok && test -f live-models-probe-ok || { cat errors.txt responses.jsonl >&2; exit 1; }
      check_auto_approve responses.jsonl
      if ! ${pkgs.nodejs}/bin/node ${testRoot}/rpc-command.js ${lib.getExe bundle.app} dotfiles-profile-check --provider fixture --model gpt-test -e ${profileProbe} >profile.jsonl 2>profile-errors.txt; then
        cat profile-errors.txt profile.jsonl >&2
        exit 1
      fi
      check_startup_errors profile-errors.txt && test -f profile-probe-ok || { cat profile-errors.txt profile.jsonl >&2; exit 1; }
      if ! ${pkgs.nodejs}/bin/node ${testRoot}/rpc-command.js ${lib.getExe bundle.app} dotfiles-profile-lifecycle --provider fixture --model gpt-test -e ${profileProbe} >lifecycle.jsonl 2>lifecycle-errors.txt; then
        cat lifecycle-errors.txt lifecycle.jsonl >&2
        exit 1
      fi
      check_startup_errors lifecycle-errors.txt && test -f lifecycle-probe-ok && test ! -f unexpected-model-turn || { cat lifecycle-errors.txt lifecycle.jsonl >&2; exit 1; }
      if ! ${pkgs.nodejs}/bin/node ${testRoot}/rpc-command.js ${lib.getExe bundle.app} dotfiles-permission-contracts --offline --provider fixture --model gpt-test --no-extensions --no-skills --no-mcp --no-prompt-templates -e ${testRoot}/permission-contracts.js >app-permissions.jsonl 2>app-permissions-errors.txt; then
        cat app-permissions-errors.txt app-permissions.jsonl >&2
        exit 1
      fi
      check_startup_errors app-permissions-errors.txt && test -f permission-contracts-ok || { cat app-permissions-errors.txt app-permissions.jsonl >&2; exit 1; }
      if [[ -f source-auth.json ]]; then
        cmp source-auth.json "$PI_CODING_AGENT_DIR/auth.json"
      else
        test ! -e "$PI_CODING_AGENT_DIR/auth.json"
      fi
    done

    mkdir "$TMPDIR/app-tui"
    cd "$TMPDIR/app-tui"
    ${pkgs.python3}/bin/python ${./test/tui.py} ${lib.getExe bundle.app} ${profileProbe}

    touch "$out"
  '';
}
