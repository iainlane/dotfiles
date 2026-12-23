{
  features,
  featureResolver,
  modelCatalog,
  guestDefinition,
}: {
  buildSystem,
  inputs,
  lib,
  pkgs,
  pkgs-stable,
  system,
  ...
}: let
  mkAssertionCheck = import ../../../lib/assertion-check.nix {inherit lib pkgs;};
  inherit (import ../../../lib/home.nix {inherit inputs lib featureResolver;}) mkHomeConfiguration mkHomeSpecialArgs;
  inherit (import ../../../lib/channels.nix {inherit inputs;}) channelFor;
  systemInstances = import ../../../lib/system-instances.nix {inherit lib featureResolver;};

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
    flakePath = "/home/fixture/dotfiles";
    features = [features.inference.librechat];
    excludes = [];
  };

  guestParameters = host: systemInstances.parametersOf guestDefinition host;

  makeHome = extra: let
    record = hostConfig // (extra.hostConfig or {});
    host =
      record
      // {
        featureNames = featureResolver.featureNames {
          inherit (record) features excludes;
          context = featureResolver.contextForHost record;
        };
      };
  in
    mkHomeConfiguration {
      homeManager = inputs.home-manager;
      inherit pkgs;
      extraSpecialArgs =
        mkHomeSpecialArgs {
          hostConfig = host;
          hostInventory = {};
          inventoryViews = {};
          inherit modelCatalog pkgs pkgs-stable;
          systems.librechat-guest = buildSystem "librechat-guest" (guestParameters host);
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

  unusedGuest.config.system.build.librechat = {
    image = "/unused/image";
    kernel = "/unused/kernel";
    initrd = "/unused/initrd";
    init = "/unused/init";
    skills = pkgs.emptyDirectory;
    localMcpServers = [];
  };

  hostManifest = home.config.dotfiles.inference.librechat.manifest.value;

  startupHome = makeHome {
    specialArgs = {
      systems.librechat-guest = unusedGuest;
      mcpServers =
        (lib.evalModules {
          modules = [
            ../../../lib/ai/mcp-server-registry.nix
            {
              servers.oauth-fixture.remote = {
                url = "https://oauth.fixture.invalid/mcp";
                auth.oauth = {};
              };
            }
          ];
        }).config.servers;
    };
    modules = [
      {
        dotfiles = {
          # Claude Code's default exclusions list servers that are missing
          # from the fixture's server set, and an exclusion of a missing
          # server fails evaluation.
          ai.harnesses.claude-code.mcpServers.exclude = lib.mkForce [];
          inference.librechat = {
            ollamaUrl = null;
            anthropicKeyFile = toString (pkgs.writeText "librechat-fixture-anthropic-key" "fixture-key");
            openaiKeyFile = null;
            openrouterKeyFile = null;
          };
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
      "${pkgs.librechat.src}/e2e/setup/mcp-oauth-on-use.mjs"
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

    guestChannel = channel: (guestParameters (hostConfig // {inherit channel;})).channel;

    guest = channel: (buildSystem "librechat-guest" (guestParameters (hostConfig // {inherit channel;}))).config;

    guestVersion = channel: (guest channel).system.nixos.version;

    nixpkgsVersion = channel:
      (channelFor {
        inherit channel pkgs pkgs-stable;
      }).nixpkgs.lib.version;
  in
    mkAssertionCheck {
      name = "librechat-guest-channel";
      assertions = [
        {
          assertion =
            lib.genAttrs channels guestChannel
            == lib.genAttrs channels lib.id
            && lib.genAttrs channels guestVersion == lib.genAttrs channels nixpkgsVersion;
          message = "The LibreChat guest system must come from the host's nixpkgs channel.";
        }
        {
          assertion = lib.all (channel: !builtins.hasContext (guest channel).system.build.librechat.init) channels;
          message = "The LibreChat guest init path must not add a host store reference.";
        }
      ];
    };

  librechat-mcp-servers = let
    # The fixture host has the registry's servers. Only context7 has a remote
    # form, and the others have only a stdio form.
    actual = {
      host = lib.attrNames hostManifest.mcpServers;
      guest = hostManifest.localMcpServers;
    };

    expected = {
      host = ["context7"];
      guest = ["git" "nixos" "playwright"];
    };
  in
    mkAssertionCheck {
      name = "librechat-mcp-servers";
      assertions = [
        {
          assertion = actual == expected;
          message = "The LibreChat host must connect to the servers that have a remote form, and the guest must run the servers that have only a stdio form.";
        }
      ];
      script = ''
        test -e ${hostManifest.skillsDirectory}/plain-technical-prose
        touch "$out"
      '';
    };
}
