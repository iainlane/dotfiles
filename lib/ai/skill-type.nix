# The type of a value in a skill registry.
{lib}: let
  harnesses = import ./harnesses.nix {inherit lib;};

  inlineSkill = lib.types.submodule {
    options = {
      frontmatter = lib.mkOption {
        type = lib.types.submodule {
          freeformType = with lib.types; attrsOf anything;

          options = {
            description = lib.mkOption {
              type = lib.types.str;
              description = "What the skill does and when to use it.";
            };

            disable-model-invocation = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = ''
                Whether only the user can invoke the skill. A tree that Codex
                reads also contains the equivalent Codex policy, in
                `agents/openai.yaml`.
              '';
            };

            user-invocable = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = ''
                Whether the user can invoke the skill as a command. Claude
                Code treats a missing field as true, but Crush treats it as
                false, so every rendered skill contains the field.
              '';
            };
          };
        };
        description = ''
          The SKILL.md frontmatter, without `name`: the skill's key is its
          name.
        '';
      };

      body = lib.mkOption {
        type = lib.types.str;
        description = "The Markdown that follows the frontmatter.";
      };
    };
  };
in
  lib.types.submodule {
    options = {
      source = lib.mkOption {
        type = lib.types.attrTag {
          path = lib.mkOption {
            type = lib.types.path;
            description = ''
              A skill directory with SKILL.md at its top. The tree installs it
              under the skill's key, so the `name` in SKILL.md must match the
              key.
            '';
          };

          collection = lib.mkOption {
            type = lib.types.path;
            description = ''
              A directory of skill directories. Each skill keeps its own
              directory name, and the key only identifies the registration.
            '';
          };

          inline = lib.mkOption {
            type = inlineSkill;
            description = "A skill defined in Nix, which the tree renders into SKILL.md.";
          };
        };
        description = "Where the skill's files come from.";
      };

      harnesses = lib.mkOption {
        type = lib.types.attrTag {
          only = lib.mkOption {
            type = lib.types.listOf harnesses.type;
            description = "The harnesses that install the skill.";
          };

          except = lib.mkOption {
            type = lib.types.listOf harnesses.type;
            description = "Harnesses that do not install the skill. All other harnesses install it.";
          };
        };
        default = {except = [];};
        description = "Which harnesses install the skill.";
      };

      runtimeDependencies = lib.mkOption {
        type = lib.types.functionTo (lib.types.listOf lib.types.package);
        default = _: [];
        defaultText = lib.literalExpression "_: []";
        description = ''
          The packages that the skill needs, chosen from the consumer's
          package set. Each consumer installs them where the skill runs, and
          may replace a package with a compatible broker for its environment.
        '';
      };
    };
  }
