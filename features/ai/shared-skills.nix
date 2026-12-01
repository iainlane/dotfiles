# The `agentSkills` contribution of `ai.skills`: the skills under ./skills/,
# the skills from external repositories and one skill per output style.
{
  lib,
  pkgs-unstable,
  ...
}: let
  defaults = import ./skill-defaults.nix {
    inherit lib;
    pkgs = pkgs-unstable;
  };
in {
  skills = defaults.skillDefinitions;
}
