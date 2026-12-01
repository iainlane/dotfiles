# Skills for every AI harness.
#
# `dotfiles.ai.skills` contains the skills that the host's features contribute
# through the `agentSkills` class (see lib/ai/skill-registry.nix). `ai.skills`
# contributes the skills defined under ./skills/, skills published in external
# repositories and consumed as flake inputs, and one skill per shared output
# style (see ./output-styles.nix), so the user can adopt a style mid-session in
# any harness by invoking the skill named after the style's stem. Each
# directory under ./skills/ has a `default.nix` with the skill's definition
# (see lib/ai/skill-type.nix).
#
# The shared instruction set (./agent-instructions.nix) and the parsed output
# styles (./output-styles.nix) are supplied to the harness modules as the
# module arguments `instructions` and `outputStyles`. System modules do not
# receive Home Manager module arguments, so
# `claude-code/managed-settings-common.nix` imports `output-styles.nix`
# directly.
#
# Each harness module declares the directories that its harness reads in
# `dotfiles.ai.harnesses.<name>.skills`. lib/ai/skill-placement.nix decides
# which skills go into each directory, and this module links them.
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

  cfg = config.dotfiles.ai;
  harnesses = import ../../lib/ai/harnesses.nix {inherit lib;};
  skillTree = import ../../lib/ai/skill-tree.nix {inherit lib pkgs;};

  runtimePackages =
    pkgs-unstable
    // lib.optionalAttrs config.programs.git.enable {git = config.programs.git.package;}
    // lib.optionalAttrs config.programs.gh.enable {gh = config.programs.gh.package;};

  harnessModule = {
    options.skills = {
      globalDirectory = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = cfg.globalSkillDirectory;
        defaultText = lib.literalExpression "config.dotfiles.ai.globalSkillDirectory";
        description = "The directory of skills that this harness shares with other harnesses, or null if it reads none.";
      };

      localDirectory = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "The directory of skills that only this harness reads, or null if it has none.";
      };

      exclude = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        description = "Keys of skills in `dotfiles.ai.skills` that this harness must not receive. The other harnesses keep them.";
      };
    };
  };

  placement = import ../../lib/ai/skill-placement.nix {inherit lib;} {
    inherit (cfg) skills;
    readers = lib.mapAttrs (_: harness: harness.skills) cfg.harnesses;
  };

  link = skills: {
    source = skillTree {inherit skills;};
    recursive = true;
  };

  localTrees = lib.filterAttrs (harness: skills: skills != {} && cfg.harnesses.${harness}.skills.localDirectory != null) placement.local;

  # Every skill that some harness on this host receives.
  receivedSkills = lib.foldl' (skills: tree: skills // tree) {} (lib.attrValues placement.global ++ lib.attrValues placement.local);
in {
  options.dotfiles.ai = {
    skills = lib.mkOption {
      type = lib.types.attrsOf (import ../../lib/ai/skill-type.nix {inherit lib;});
      default = {};
      description = "Skills for the AI harnesses, keyed by registration.";
    };

    globalSkillDirectory = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.agents/skills";
      defaultText = lib.literalExpression ''"''${config.home.homeDirectory}/.agents/skills"'';
      description = "The directory of skills that harnesses following the Agent Skills user location read.";
    };

    harnesses = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule harnessModule);
      default = {};
      description = "The harnesses on this host that read skills, keyed by one of: ${lib.concatStringsSep ", " harnesses.names}.";
    };
  };

  config = {
    dotfiles.ai.skills = agentSkills.skills;

    assertions =
      map (message: {
        assertion = false;
        inherit message;
      })
      placement.errors;

    home.packages = lib.unique (lib.concatMap (skill: skill.runtimeDependencies runtimePackages) (lib.attrValues receivedSkills));

    home.file =
      lib.mapAttrs (_: link) placement.global
      // lib.mapAttrs' (harness: skills: lib.nameValuePair cfg.harnesses.${harness}.skills.localDirectory (link skills)) localTrees;

    _module.args = {
      inherit instructions outputStyles;
      skillRuntimePackages = runtimePackages;
    };
  };
}
