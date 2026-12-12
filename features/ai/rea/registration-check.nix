{features}: {
  lib,
  inputs,
  pkgs,
  system,
  ...
}: let
  rea = import ./runtime.nix {inherit pkgs;};
  servers =
    (lib.evalModules {
      specialArgs.pkgs-unstable = pkgs;
      modules = [../../../lib/ai/mcp-server-registry.nix ./mcp-servers.nix];
    }).config.servers;
  server = servers.rea.stdio;
  mcp = import ../../../lib/ai/mcp-servers.nix {inherit lib;};
  mcpServersFor = harness:
    mcp.forHarness {
      inherit servers harness;
      secretFile = _: null;
      inherit (pkgs) mkMcpRemoteServer;
    };
  home = import ./home-manager.nix {pkgs-unstable = pkgs;};
  config = {
    catppuccin.accent = "mauve";
    dotfiles = {
      ai = {
        skills = {};
        harnesses.crush.skills = {
          globalDirectory = "/home/fixture/.agents/skills";
          localDirectory = "/home/fixture/.config/crush/skills";
        };
        proseLint.enable = false;
        pi.openaiApiKeyFile = null;
      };
      codex.hooks = {};
      opencode.cliConfig = {};
    };
    home.homeDirectory = "/home/fixture";
    xdg.configHome = "/home/fixture/.config";
  };
  args = {
    inherit config lib pkgs system mcpServersFor;
    inherit inputs;
    pkgs-unstable = pkgs;
    instructions = {};
    outputStyles = {};
    defaultModels.openai = "fixture";
    modelCatalog = {};
    hostConfig.homeDirectory = config.home.homeDirectory;
  };
  apply = path: import path args;
  actual = {
    claude = (apply ../claude-code/home-manager.nix).config.programs.claude-code.mcpServers.rea;
    codex = (apply ../codex/system-config.nix).config.environment.etc."codex/config.toml".source.value.mcp_servers.rea;
    opencode = (apply ../opencode/home-manager.nix).config.programs.opencode.settings.mcp.servers.rea;
    copilot = (builtins.fromJSON (builtins.unsafeDiscardStringContext (apply ../copilot-cli/home-manager.nix).home.file.".copilot/mcp-config.json".source.text)).servers.rea;
    crush = (builtins.fromJSON (builtins.unsafeDiscardStringContext (apply ../crush/home-manager.nix).xdg.configFile."crush/crush.json".source.text)).mcp.rea;
    antigravity = (apply ../antigravity-cli/home-manager.nix).config.programs.antigravity-cli.mcpServers.rea;
    desktop =
      (builtins.fromJSON (builtins.unsafeDiscardStringContext
        (import ../claude-desktop/config-file.nix {
          inherit lib pkgs;
          servers = mcpServersFor "claude-desktop";
        }).text)).mcpServers.rea;
    pi = (builtins.fromJSON (builtins.unsafeDiscardStringContext (apply ../pi/home-manager.nix).config.home.file.".pi/agent/mcp.json".text)).mcpServers.rea;
    cli = map toString home.home.packages;
    skill = (import ./agent-skills.nix {pkgs-unstable = pkgs;}).skills.reverse-engineer-anything;
    activation = home.home.activation or {};
    herdr = {
      homeManager = features.ai.herdr.homeManager != null;
      system = features.ai.herdr.system != null;
    };
  };
  stdio = server // {type = "stdio";};
  expected = {
    claude = stdio // {enabled = true;};
    codex = server // {enabled = true;};
    opencode = {
      type = "local";
      command = [server.command] ++ server.args;
      disabled = false;
    };
    copilot = stdio // {tools = ["*"];};
    crush = stdio;
    antigravity = server;
    pi = server;
    desktop = server;
    cli = ["${rea}" "${pkgs.ghidra}" "${pkgs.kuna}"];
    skill.source.path = "${rea}/share/skills/rea/reverse-engineer-anything";
    activation = {};
    herdr = {
      homeManager = true;
      system = true;
    };
  };
in {
  rea-registration = assert lib.assertMsg (actual == expected) "REA CLI, skill and harness registrations differ from the configured runtime.";
    pkgs.runCommandLocal "rea-registration" {} ''
      touch "$out"
    '';
}
