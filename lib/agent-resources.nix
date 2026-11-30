# Evaluates the agent resources that a system's features contribute, for a
# resolution context and a feature selection.
{
  lib,
  featureResolver,
}: {
  evalAgentSkills = {
    context,
    name,
    features,
    excludes ? [],
    specialArgs,
  }:
    (lib.evalModules {
      class = "agentSkills";
      inherit specialArgs;
      modules =
        [../features/ai/skill-registry.nix]
        ++ featureResolver.modulesFor {
          class = "agentSkills";
          inherit context;
          inherit (featureResolver.resolveSelection {inherit context name features excludes;}) ordered;
        };
    }).config;
}
