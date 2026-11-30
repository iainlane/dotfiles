# The agent skills that a system's features contribute through the
# `agentSkills` class.
{lib, ...}: {
  options.skills = lib.mkOption {
    type = lib.types.attrsOf (import ./skill-type.nix {inherit lib;});
    default = {};
    description = "Skills for the AI harnesses, keyed by registration.";
  };
}
