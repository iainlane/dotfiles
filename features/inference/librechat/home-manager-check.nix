{
  features,
  featureResolver,
  modelCatalog,
}: {
  inputs,
  lib,
  pkgs,
  system,
  flakeContext,
  flakeContexts,
  ...
}: let
  mkAssertionCheck = import ../../../lib/assertion-check.nix {inherit lib pkgs;};
  inherit (import ../../../lib/home.nix {inherit inputs lib featureResolver;}) mkHomeConfiguration;
  inherit (import ../../../lib/channels.nix {inherit inputs;}) channelFor;

  hostConfig = {
    name = "librechat-fixture";
    arch = pkgs.stdenv.hostPlatform.parsed.cpu.name;
    os =
      if pkgs.stdenv.hostPlatform.isDarwin
      then "darwin"
      else "generic-linux";
    inherit system;
    channel = "unstable";
    homeDirectory = "/home/fixture";
    features = [features.inference.librechat];
    excludes = [];
  };

  # The fixture host selects only LibreChat, so give it the shared skills
  # directly. A real host gets them through `ai.skills`.
  sharedSkills =
    (lib.evalModules {
      specialArgs = {inherit inputs;};
      modules = [../../ai/skill-registry.nix ../../ai/shared-skills.nix];
    }).config;

  makeHome = extra: let
    host = hostConfig // (extra.hostConfig or {});
  in
    mkHomeConfiguration {
      homeManager = inputs.home-manager;
      inherit pkgs;
      extraSpecialArgs =
        {
          inherit inputs modelCatalog flakeContext flakeContexts;
          hostConfig = host;
          defaultModels = modelCatalog.defaults;
          pkgs-unstable = pkgs;
          agentSkills = sharedSkills;
        }
        // (extra.specialArgs or {});
      modules =
        featureResolver.resolveFeatures {
          class = "homeManager";
          hostConfig = host;
        }
        ++ [
          inputs.sops-nix.homeManagerModules.sops
          {
            home = {
              username = "fixture";
              inherit (hostConfig) homeDirectory;
              stateVersion = "26.05";
            };
          }
        ]
        ++ (extra.modules or []);
    };

  home = makeHome {};
  control = lib.findFirst (package: lib.getName package == "librechatctl") (throw "The LibreChat control wrapper is missing.") home.config.home.packages;

  unusedGuest = {
    image = "/unused/image";
    kernel = "/unused/kernel";
    initrd = "/unused/initrd";
    init = "/unused/init";
  };

  bundleHome = excludeBundles: (makeHome {
    specialArgs.librechatGuest = unusedGuest;
    modules = [
      {
        dotfiles.ai.bundles.fixture = {
          mcpServers.fixture-server.command = "/fixture/bin/server";
          skills.fixture-skill.source.inline = {
            frontmatter.description = "Fixture skill.";
            body = "Fixture skill.\n";
          };
        };
        dotfiles.inference.librechat.excludeBundles = excludeBundles;
      }
    ];
  });

  excludedBundle = (bundleHome ["fixture"]).config;

  excludedManifest = excludedBundle.dotfiles.inference.librechat.manifest.value;

  startupHome = makeHome {
    specialArgs.librechatGuest = unusedGuest;
    modules = [
      {
        dotfiles.ai = {
          mcpServers = lib.mkForce {
            oauth-fixture = {
              url = "https://oauth.fixture.invalid/mcp";
              startup = false;
              requiresOAuth = true;
            };
          };
          skills = lib.mkForce {};
        };
        dotfiles.inference.librechat = {
          ollamaUrl = null;
          anthropicKeyFile = toString (pkgs.writeText "librechat-fixture-anthropic-key" "fixture-key");
          openaiKeyFile = null;
          openrouterKeyFile = null;
        };
      }
    ];
  };

  darwin = pkgs.stdenv.hostPlatform.isDarwin;
  python = pkgs.python3.withPackages (packages: [packages.pydantic packages.pymongo packages.structlog]);
  agent = startupHome.config.launchd.agents.librechat.config;
  service = startupHome.config.systemd.user.services.librechat.Service;
  workingDirectory =
    if darwin
    then agent.WorkingDirectory
    else service.WorkingDirectory or null;
  startupConfiguration = pkgs.writeText "librechat-startup.json" (builtins.toJSON {
    manifest = toString startupHome.config.dotfiles.inference.librechat.manifest;
    runtime = lib.getExe pkgs.librechat-runtime;
    searchFixture = assert lib.assertMsg (lib.versionOlder "1.55.0" pkgs.meilisearch.version) "LibreChat upgrade coverage needs a database fixture older than the current engine.";
      ./fixtures/meilisearch-1.55.0.tar.gz;
    fixtureCommand = [
      (lib.getExe pkgs.nodejs_24)
      "${pkgs.librechat.src}/e2e/setup/mcp-nonblocking.mjs"
    ];
    fixturePackageRoot = "${pkgs.librechat}/lib/node_modules/LibreChat";
    command =
      if darwin
      then agent.ProgramArguments
      else service.ExecStart;
    environment =
      if darwin
      then
        {PATH = "/usr/bin:/bin:/usr/sbin:/sbin";}
        // (
          if agent.EnvironmentVariables == null
          then {}
          else agent.EnvironmentVariables
        )
      else service.Environment or [];
    workingDirectory =
      if workingDirectory != null
      then workingDirectory
      else if darwin
      then "/"
      else startupHome.config.home.homeDirectory;
  });

  actual = {
    manifest = builtins.isString home.config.dotfiles.inference.librechat.manifest.drvPath;
    archive = home.config.dotfiles.agentsview.dataDir;
    models = home.config.dotfiles.inference.ollama.models;
  };

  expected = {
    manifest = true;
    archive = "/home/fixture/.agentsview";
    models = map (name: {
      inherit name;
      aliases = [];
      parameters = {};
    }) ["qwen3:4b" "qwen3-embedding:0.6b"];
  };
in {
  librechat-startup =
    if darwin
    then
      pkgs.runCommand "librechat-startup" {
        nativeBuildInputs = [python];
        __darwinAllowLocalNetworking = true;
      } ''
        python3 ${./startup-test.py} ${startupConfiguration}
        touch "$out"
      ''
    else
      # MongoDB's allocator needs sysfs. A plain Linux build sandbox omits sysfs.
      pkgs.testers.runNixOSTest {
        name = "librechat-startup";
        nodes.machine = {lib, ...}: {
          networking.useDHCP = false;
          users.users.fixture = {
            isNormalUser = true;
            uid = 1000;
          };
          virtualisation = {
            memorySize = 4096;
            cores = 2;
            vlans = lib.mkForce [];
            qemu.networkingOptions = lib.mkForce ["-nic none"];
          };
        };
        testScript = ''
          machine.start()
          # Unlike succeed, wait_for_unit always enforces a time limit.
          machine.succeed("systemctl start multi-user.target")
          machine.succeed("su - fixture -c '${python}/bin/python3 ${./startup-test.py} ${startupConfiguration}'")
        '';
      };

  librechat-home-manager = mkAssertionCheck {
    name = "librechat-home-manager";
    assertions = [
      {
        assertion = actual == expected;
        message = "LibreChat must evaluate without selecting the AgentsView or Ollama service features.";
      }
    ];
    script = ''
      ${lib.getExe control} >help 2>errors
      grep -F librechatctl help
      test ! -s errors
      ${lib.getExe control} --yes bootstrap --help >help 2>errors
      grep -F -- --password-file help
      test ! -s errors
      ${lib.getExe control} reset --help --yes >help 2>errors
      grep -F -- --conversation help
      test ! -s errors
      if ${lib.getExe control} --yes bootstrap >output 2>errors; then
        echo "Bootstrap accepted missing non-interactive input" >&2
        exit 1
      else
        test "$?" -eq 2
      fi
      test ! -s output
      grep -F 'Non-interactive bootstrap requires --email and --name.' errors
      touch "$out"
    '';
  };

  librechat-guest-channel = let
    channels = ["stable" "unstable"];
    guest = channel: (makeHome {hostConfig = {inherit channel;};}).config.dotfiles.inference.librechat.manifest.value.guest;

    # The guest's `init` is in its system toplevel, whose name ends with the
    # NixOS version.
    guestVersion = channel: lib.last (lib.splitString "-" (baseNameOf (dirOf (guest channel).init)));

    nixpkgsVersion = channel:
      (channelFor {
        inherit channel;
        inherit (flakeContext) pkgs pkgs-stable;
      }).nixpkgs.lib.version;
  in
    mkAssertionCheck {
      name = "librechat-guest-channel";
      assertions = [
        {
          assertion = lib.genAttrs channels guestVersion == lib.genAttrs channels nixpkgsVersion;
          message = "The LibreChat guest system must come from the host's nixpkgs channel.";
        }
        {
          assertion = lib.all (channel: !builtins.hasContext (guest channel).init) channels;
          message = "The LibreChat guest init path must not add a host store reference.";
        }
      ];
    };

  librechat-bundle-exclusion = let
    actual = {
      shared = {
        server = excludedBundle.dotfiles.ai.mcpServers ? fixture-server;
        skill = excludedBundle.dotfiles.ai.skills ? fixture-skill;
      };
      librechat.server = lib.elem "fixture-server" excludedManifest.localMcpServers;
      unknownBundleRejected = !(builtins.tryEval (bundleHome ["missing"]).config.home.username).success;
    };

    expected = {
      shared = {
        server = true;
        skill = true;
      };
      librechat.server = false;
      unknownBundleRejected = true;
    };
  in
    mkAssertionCheck {
      name = "librechat-bundle-exclusion";
      assertions = [
        {
          assertion = actual == expected;
          message = "LibreChat must leave out every MCP server and skill of an excluded bundle, and the shared registries must keep them.";
        }
      ];
      script = ''
        test -e ${excludedManifest.skillsDirectory}/plain-technical-prose
        test ! -e ${excludedManifest.skillsDirectory}/fixture-skill
        touch "$out"
      '';
    };
}
