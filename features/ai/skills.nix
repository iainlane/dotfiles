# Skills for every AI harness.
#
# `dotfiles.ai.skills` contains the skills that the host's features contribute
# through the `agentSkills` class (see ./skill-registry.nix), and the skills of
# the bundles. `ai.skills` contributes the skills defined under ./skills/,
# skills published in external repositories and consumed as flake inputs,
# and one skill per shared output style (see ./output-styles.nix), so the
# user can adopt a style mid-session in any harness by invoking the skill
# named after the style's stem. Each directory under ./skills/ has a
# `default.nix` with the skill's definition (see ./skill-type.nix).
#
# The shared instruction set (./agent-instructions.nix) and the parsed output
# styles (./output-styles.nix) are supplied to the harness modules as the
# module arguments `instructions` and `outputStyles`, beside `skillTree`.
# System modules do not receive Home Manager module arguments, so
# `claude-code/managed-settings-common.nix` imports `output-styles.nix`
# directly.
#
# `skillTree` (see ./skill-tree.nix) assembles a set of skills into one
# directory, leaving out any skill named in `excludes`. The shared set is
# linked into `~/.agents/skills`, the harness-neutral location. A harness that
# reads only its own directory links the tree itself, through the `skillTree`
# module argument, and that is where it drops unwanted skills.
{
  agentSkills,
  config,
  inputs,
  lib,
  pkgs,
  pkgs-unstable,
  ...
}: let
  defaults = import ./skill-defaults.nix {inherit inputs lib;};
  inherit (defaults) instructions outputStyles;

  harnesses = import ./harnesses.nix {inherit lib;};

  # The harnesses that read `~/.agents/skills`.
  sharedReaders = ["antigravity-cli" "codex" "copilot-cli" "crush" "opencode" "pi"];

  skillTree = import ./skill-tree.nix {inherit lib pkgs;};
  runtimePackages =
    pkgs-unstable
    // lib.optionalAttrs config.programs.git.enable {git = config.programs.git.package;}
    // lib.optionalAttrs config.programs.gh.enable {gh = config.programs.gh.package;};
in {
  options.dotfiles.ai = {
    skills = lib.mkOption {
      type = lib.types.attrsOf (import ./skill-type.nix {inherit lib;});
      default = {};
      description = "Skills for the AI harnesses, keyed by registration.";
    };

    bundles = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options.skills = lib.mkOption {
          type = lib.types.attrsOf (import ./skill-type.nix {inherit lib;});
          default = {};
          description = "Skills in the bundle. They are merged into dotfiles.ai.skills.";
        };
      });
    };
  };

  config = {
    dotfiles.ai.skills = lib.mkMerge ([agentSkills.skills] ++ lib.mapAttrsToList (_: bundle: bundle.skills) config.dotfiles.ai.bundles);

    home.packages = lib.unique (lib.concatMap (skill: skill.runtimeDependencies runtimePackages) (lib.attrValues config.dotfiles.ai.skills));

    home.file.".agents/skills" = {
      source = skillTree {skills = harnesses.allowedForAll sharedReaders config.dotfiles.ai.skills;};
      recursive = true;
    };

    _module.args = {
      inherit instructions outputStyles skillTree;
      skillRuntimePackages = runtimePackages;
    };
  };
}
