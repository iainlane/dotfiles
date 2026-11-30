# The agent skills that a system's features contribute through the
# `agentSkills` class.
{lib, ...}: {
  options = {
    skills = lib.mkOption {
      type = lib.types.attrsOf (import ./skill-type.nix {inherit lib;});
      default = {};
      description = ''
        Skills for every AI harness, keyed by skill name. A value is either a
        `skill` defined in Nix or a `directory` that contains one or more
        skills.
      '';
    };

    runtimeDependencies = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = {};
      description = "Nix package attributes required by each entry in `skills`. Consumers may replace a package with a compatible broker for their execution environment.";
    };
  };
}
