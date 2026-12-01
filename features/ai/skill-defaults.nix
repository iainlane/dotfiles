{
  lib,
  pkgs,
}: let
  dir = ./skills;

  subdirs =
    lib.filterAttrs
    (_name: type: type == "directory")
    (builtins.readDir dir);

  runtimeDependencies = {
    stacked-prs = pkgs: [pkgs.git pkgs.gh];
  };

  local =
    lib.mapAttrs
    (name: _:
      {source.inline = import (dir + "/${name}");}
      // lib.optionalAttrs (runtimeDependencies ? ${name}) {
        runtimeDependencies = runtimeDependencies.${name};
      })
    subdirs;

  external = {
    gh-stack = {
      source.path = "${pkgs.gh-stack}/share/skills/gh-stack/gh-stack";
      runtimeDependencies = pkgs: [pkgs.git pkgs.gh pkgs.gh-stack];
    };
  };

  instructions = import ./agent-instructions.nix {inherit lib;};

  outputStyles = import ./output-styles.nix {inherit lib;};

  styleSkill = stem: style: {
    source.inline = {
      frontmatter.description = "Adopt the ${style.name} output style (${style.description}). ${
        if stem == outputStyles.default.stem
        then "Use when writing or auditing comments, commit messages, documentation or any prose that goes into a repository, and whenever the user asks for this style."
        else "Use when the user asks for output in this style."
      }";

      body = ''
        Apply the ${style.name} output style below to all prose you write for the
        rest of the session. This style replaces any output style that was active
        before; all other instructions still apply.

        ${style.body}'';
    };
  };

  styles = lib.mapAttrs styleSkill outputStyles.styles;
  skillDefinitions = local // external // styles;

  normalised = lib.evalModules {
    modules = [
      {
        options.skills = lib.mkOption {
          type = lib.types.attrsOf (import ../../lib/ai/skill-type.nix {inherit lib;});
        };
        config.skills = skillDefinitions;
      }
    ];
  };
in {
  inherit instructions outputStyles skillDefinitions;
  skills = normalised.config.skills;
}
