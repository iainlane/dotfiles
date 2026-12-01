# Tooling for the AI harnesses. Each attribute depends only on the package
# set that this overlay is applied to, and on the upstream stable set for the
# same system.
{
  inputs,
  upstreamPackageSetsFor,
}: final: _prev: let
  harnessTools = import ../lib/ai/harness-tools.nix {pkgs = final;};
  mcpRemote = import ../lib/ai/mcp-remote.nix {
    inherit (final) lib;
    pkgs = final;
  };
in {
  agentHarnessTools = harnessTools.packages;
  wrapAgentHarness = harnessTools.wrap;
  mkMcpRemoteServer = mcpRemote.mkServer;

  # Read it from `pkgs-unstable`. The server definitions come from unstable
  # on every channel.
  mcpServerRegistry = import ../lib/ai/mcp-server-definitions.nix {
    inherit inputs;
    pkgs-stable = (upstreamPackageSetsFor final).nixpkgs-stable;
    pkgs = final;
  };
}
