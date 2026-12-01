{
  config,
  inputs,
  instructions,
  lib,
  pkgs,
  system,
  ...
}: let
  wrappedCodex = pkgs.wrapAgentHarness {
    package = inputs.llm-agents.packages.${system}.codex;
    binName = "codex";
  };

  codexHome =
    config.home.sessionVariables.CODEX_HOME
      or "${config.home.homeDirectory}/.codex";
in {
  programs.codex = {
    enable = true;
    package = wrappedCodex;

    context = instructions.concatenated;
  };

  # Codex installs its own system skills into this directory, so the tree is
  # linked file by file.
  dotfiles.ai.harnesses.codex.skills = {
    localDirectory = "${codexHome}/skills";
    render = import ./skill-render.nix {inherit lib;};
  };

  # The background daemon runs `current/bin/codex` from this directory. When
  # the link is missing, codex tries to copy its own package here, which only
  # an upstream install layout supports. Codex writes the link itself on that
  # path, so `force` lets the next switch replace it.
  home.file."${codexHome}/packages/app-server-daemon/current" = {
    source = wrappedCodex;
    force = true;
  };
}
