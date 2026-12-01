# Evaluates the agent resources that a system's features contribute, for a
# resolution context and a feature selection.
{
  lib,
  featureResolver,
}: let
  evalClass = {
    class,
    registry,
  }: {
    context,
    name,
    features,
    excludes ? [],
    specialArgs,
  }:
    (lib.evalModules {
      inherit class specialArgs;
      modules =
        [registry]
        ++ featureResolver.modulesFor {
          inherit class context;
          inherit (featureResolver.resolveSelection {inherit context name features excludes;}) ordered;
        };
    }).config;
in {
  evalAgentSkills = evalClass {
    class = "agentSkills";
    registry = ./skill-registry.nix;
  };

  evalMcpServers = evalClass {
    class = "mcpServers";
    registry = ./mcp-server-registry.nix;
  };
}
