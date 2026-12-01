# Assembles a set of skills (see ./skill-type.nix) into one directory, leaving
# out any skill named in `excludes`.
#
# An `inline` source is rendered into `<name>/SKILL.md`. Each of `renderers`
# is a harness's function from an inline skill, with its `name`, to extra
# `frontmatter` and extra `files` (a path in the skill's directory mapped to
# its text). The tree adds the results of every renderer, so a tree that
# several harnesses read contains each harness's additions. A harness ignores
# the frontmatter keys and files of the others.
#
# A `path` source is linked under its key. The Agent Skills format requires a
# skill's `name` to match its directory name, and the frontmatter can only be
# read once the source is built, so the tree's build checks the name. A
# `collection` source is linked unchanged, and each skill in it keeps its own
# directory name.
#
# `buildEnv` then merges the skills, and aborts the build when two skills with
# one name differ.
{
  lib,
  pkgs,
}: let
  toYAML = lib.generators.toYAML {};

  renderFrontmatter = frontmatter:
    lib.concatStrings (lib.mapAttrsToList (key: value: "${key}: ${toYAML value}\n") frontmatter);

  # Codex skips a skill whose SKILL.md is a symlink, so the rendered files are
  # copied into the skill's directory.
  renderSkill = renderers: name: inline: let
    rendered = map (render: render (inline // {inherit name;})) renderers;
    frontmatter = lib.foldl' (merged: result: merged // result.frontmatter or {}) inline.frontmatter rendered;
    extraFiles = lib.foldl' (merged: result: merged // result.files or {}) {} rendered;

    files =
      {
        "SKILL.md" = pkgs.writeText "SKILL.md" ''
          ---
          ${renderFrontmatter (frontmatter // {inherit name;})}---

          ${inline.body}'';
      }
      // lib.mapAttrs (path: pkgs.writeText (baseNameOf path)) extraFiles;
  in
    pkgs.runCommandLocal "skills-${name}" {} (lib.concatStrings (lib.mapAttrsToList (path: file: ''
        install -D --mode=0444 ${file} "$out"/${lib.escapeShellArg "${name}/${path}"}
      '')
      files));

  linkPath = name: source:
    pkgs.runCommandLocal "skills-${name}" {inherit source;} ''
      mkdir "$out"
      ln -s "$source" "$out"/${lib.escapeShellArg name}
    '';

  checkPathName = name: ''
    actual=$(awk 'NR == 1 && $0 == "---" { frontmatter = 1; next }
      frontmatter && $0 == "---" { exit }
      frontmatter && /^name:/ { sub(/^name:[[:space:]]*/, ""); gsub(/["\047]/, ""); print; exit }' "$out"/${lib.escapeShellArg name}/SKILL.md)
    if [ "$actual" != ${lib.escapeShellArg name} ]; then
      echo "skill ${name}: its SKILL.md gives the name '$actual'" >&2
      exit 1
    fi
  '';

  linkCollection = name: source:
    pkgs.runCommandLocal "skills-${name}" {inherit source;} ''
      ln -s "$source" "$out"
    '';

  asSkillDirectory = renderers: name: {source, ...}:
    if source ? inline
    then renderSkill renderers name source.inline
    else if source ? path
    then linkPath name "${source.path}"
    else linkCollection name "${source.collection}";
in
  # The excluded names are checked against the merged tree, after the build,
  # because a directory of skills only reveals its names once it is built. A
  # name that matches nothing fails the build, so a stale exclusion cannot
  # linger after a skill is renamed or removed.
  {
    skills,
    excludes ? [],
    renderers ? [],
  }:
    pkgs.buildEnv {
      name = "skills";
      paths = lib.mapAttrsToList (asSkillDirectory renderers) skills;

      postBuild =
        lib.concatMapStringsSep "\n" checkPathName (lib.attrNames (lib.filterAttrs (_: skill: skill.source ? path) skills))
        + lib.concatMapStringsSep "\n" (name: ''
          if [ ! -e "$out"/${lib.escapeShellArg name} ]; then
            echo "skill exclusion ${name} matches no skill in the tree" >&2
            exit 1
          fi

          rm -r "$out"/${lib.escapeShellArg name}
        '')
        excludes;
    }
