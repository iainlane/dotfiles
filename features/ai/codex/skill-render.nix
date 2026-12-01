# Codex ignores `disable-model-invocation` in the SKILL.md frontmatter and
# reads the same setting from `agents/openai.yaml` as
# `policy.allow_implicit_invocation`.
{lib}: skill: {
  files = lib.optionalAttrs skill.frontmatter.disable-model-invocation {
    "agents/openai.yaml" = ''
      ${lib.generators.toYAML {} {policy.allow_implicit_invocation = false;}}
    '';
  };
}
