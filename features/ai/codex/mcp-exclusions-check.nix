{
  lib,
  pkgs,
  ...
}: let
  server = path: {
    stdio = null;
    remote = {
      url = "https://example.invalid/${path}";
      auth.none = {};
    };
    harnesses.except = [];
  };

  mcpArgs = {
    inherit pkgs;
    hostConfig.name = "fixture";
    secrets.exists = _: false;
    mcpServers = {
      excluded = server "excluded";
      retained = server "retained";
    };
    hostInventory =
      (lib.evalModules {
        class = "inventory";
        modules = [
          ../mcp-inventory.nix
          {
            ai.mcpServers.exclude = {
              codex = ["excluded"];
              vscode = ["retained"];
            };
          }
        ];
      }).config;
  };

  home = import ../mcp.nix (mcpArgs
    // {
      inherit lib;
      config.dotfiles.ai.harnesses = {};
    });

  evaluated = lib.evalModules {
    specialArgs = mcpArgs // {defaultModels.openai = "fixture";};
    modules = [
      ./system-config.nix
      {options.environment.etc = lib.mkOption {type = lib.types.attrsOf lib.types.anything;};}
    ];
  };
in {
  codex-mcp-exclusions =
    pkgs.runCommandLocal "codex-mcp-exclusions" {
      codexConfig = evaluated.config.environment.etc."codex/config.toml".source;
      vscodeServers = builtins.toJSON home.programs.mcp.servers;
      otherHarnessServers = builtins.toJSON (home._module.args.mcpServersFor "opencode");
      nativeBuildInputs = [pkgs.python3];
    } ''
      python3 <<'PY'
      import json
      import os
      import tomllib

      with open(os.environ["codexConfig"], "rb") as config:
          servers = tomllib.load(config)["mcp_servers"]
      assert servers == {
          "retained": {"url": "https://example.invalid/retained", "enabled": True},
      }, servers

      vscode_servers = json.loads(os.environ["vscodeServers"])
      assert vscode_servers == {
          "excluded": {"url": "https://example.invalid/excluded"},
      }, vscode_servers

      other_servers = json.loads(os.environ["otherHarnessServers"])
      assert other_servers == {
          "excluded": {"url": "https://example.invalid/excluded"},
          "retained": {"url": "https://example.invalid/retained"},
      }, other_servers
      PY
      touch "$out"
    '';
}
