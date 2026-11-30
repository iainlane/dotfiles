# Tooling for the AI harnesses. Each attribute depends only on the package
# set that this overlay is applied to, and on the stable set for the same
# system.
{
  flakeContexts,
  inputs,
}: final: _prev: let
  harnessTools = import ../features/ai/harness-tools.nix {pkgs = final;};
  mcpRemote = import ../features/ai/mcp-remote.nix {
    inherit (final) lib;
    pkgs = final;
  };
in {
  agentHarnessTools = harnessTools.packages;
  wrapAgentHarness = harnessTools.wrap;
  mkMcpRemoteServer = mcpRemote.mkServer;

  # Read it from `pkgs-unstable`. The server definitions come from unstable
  # on every channel.
  mcpServerRegistry = import ../features/ai/mcp-server-definitions.nix {
    inherit inputs;
    inherit (flakeContexts.${final.stdenv.hostPlatform.system}) pkgs-stable;
    pkgs = final;
  };
}
