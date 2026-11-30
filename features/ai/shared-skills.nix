# The `agentSkills` contribution of `ai.skills`: the skills under ./skills/,
# the skills from external repositories and one skill per output style.
{
  inputs,
  lib,
  ...
}: let
  defaults = import ./skill-defaults.nix {inherit inputs lib;};
in {
  skills = defaults.skillDefinitions;
  inherit (defaults) runtimeDependencies;
}
