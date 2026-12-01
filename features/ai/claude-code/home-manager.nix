{
  config,
  inputs,
  instructions,
  lib,
  mcpServersFor,
  outputStyles,
  pkgs,
  system,
  ...
}: let
  # Claude Code receives the default style's body twice on purpose: as an
  # output style (see `outputStyles` below) for the main agent, and as a rule
  # file for subagents, which run their own system prompt and are given no
  # output style.
  claudeCodeInstructions = instructions.harnesses.claudeCode;

  # Claude Code's `.mcp.json` schema: `type` of http/stdio plus `enabled`.
  mkMcpServer = server:
    (lib.removeAttrs server ["disabled"])
    // lib.optionalAttrs (server ? url) {type = "http";}
    // lib.optionalAttrs (server ? command) {type = "stdio";}
    // {enabled = !(server.disabled or false);};

  # The Codex plugin's hooks and commands run `node`, and its scripts start
  # `codex app-server`, both from PATH.
  wrappedClaudeCode = pkgs.wrapAgentHarness {
    package = inputs.llm-agents.packages.${system}.claude-code;
    binName = "claude";
    extraWrapperArgs = [
      "--prefix"
      "PATH"
      ":"
      (lib.makeBinPath [
        pkgs.nodejs
        inputs.llm-agents.packages.${system}.codex
      ])
      "--set-default"
      "CLAUDE_CODE_TMPDIR"
      "${config.xdg.stateHome}/claude/tmp"
    ];
  };
in {
  options.dotfiles.claudeCode = {
    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = wrappedClaudeCode;
      description = ''
        Claude Code with the shared tools on its PATH. `programs.claude-code`
        installs this package, except on a host with
        `ai.claude-code.teamclaude`, where it installs a launcher around this
        package.
      '';
    };
  };

  config = let
    cfg = config.dotfiles.claudeCode;
  in {
    dotfiles.ai.harnesses.claude-code = {
      # Claude Code reads only its own directory.
      skills = {
        globalDirectory = null;
        localDirectory = "${config.programs.claude-code.configDir}/skills";
        exclude = ["asd-ste100" "gh-stack" "stacked-prs"];
      };

      # Neither these servers nor the excluded skills are used from Claude
      # Code: the built-in git tooling, the Chrome extension and the bundled
      # skills cover the same ground. The other harnesses still receive them.
      mcpServers.exclude = ["context7" "git" "playwright"];
    };

    programs.claude-code = {
      enable = true;
      package = lib.mkDefault cfg.package;
      configDir = "${config.xdg.configHome}/claude";

      enableMcpIntegration = false;
      mcpServers = lib.mapAttrs (_name: mkMcpServer) (mcpServersFor "claude-code");

      plugins.codex = "${inputs.codex-plugin-cc}/plugins/codex";

      # Shared instructions as auto-loaded rule files.
      rules = claudeCodeInstructions.files;

      # Shared output styles from ../output-style/.
      outputStyles = outputStyles.files;
    };

    xdg.configFile."ccstatusline/settings.json".source =
      (pkgs.formats.json {}).generate "ccstatusline-settings.json"
      (import ./ccstatusline {inherit pkgs lib;});
  };
}
