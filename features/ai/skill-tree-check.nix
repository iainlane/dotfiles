{pkgs, ...}: let
  inherit (pkgs) lib;

  skillTree = import ../../lib/ai/skill-tree.nix {inherit lib pkgs;};

  # A user-only skill from elsewhere, which brings its own Codex policy.
  directorySkill = pkgs.runCommandLocal "directory-skill" {} ''
    install -D --mode=0444 ${pkgs.writeText "SKILL.md" ''
      ---
      name: directory
      description: A fixture skill.
      disable-model-invocation: true
      ---

      # directory
    ''} "$out"/SKILL.md

    install -D --mode=0444 ${pkgs.writeText "openai.yaml" ''
      policy:
        allow_implicit_invocation: false
    ''} "$out"/agents/openai.yaml
  '';

  bundledSkill = name:
    pkgs.writeText "SKILL.md" ''
      ---
      name: ${name}
      description: A fixture skill.
      ---

      # ${name}
    '';

  # A directory of skills, with no SKILL.md at its top.
  skillBundle = pkgs.runCommandLocal "skill-bundle" {} ''
    install -D --mode=0444 ${bundledSkill "bundled"} "$out"/bundled/SKILL.md
    install -D --mode=0444 ${bundledSkill "unwanted"} "$out"/unwanted/SKILL.md
  '';

  evalSkills = definitions:
    (lib.evalModules {
      modules = [
        ../../lib/ai/skill-registry.nix
        {config.skills = definitions;}
      ];
    }).config.skills;

  skills = evalSkills fixtures;

  # A renderer that adds a frontmatter key, and the Codex renderer, which adds
  # a file.
  markAutomatic = skill: {frontmatter = lib.optionalAttrs (skill.name == "automatic") {rendered = true;};};
  codexRender = import ./codex/skill-render.nix {inherit lib;};

  tree = skillTree {
    inherit skills;
    excludes = ["unwanted"];
    renderers = [markAutomatic codexRender];
  };

  # Without renderers, an inline skill has only its SKILL.md.
  plainTree = skillTree {inherit skills;};

  fixtures = {
    manual.source.inline = {
      frontmatter = {
        description = "A fixture skill.";
        disable-model-invocation = true;
        allowed-tools = ["Read"];
      };
      body = "# manual\n";
    };

    automatic.source.inline = {
      frontmatter.description = "A fixture skill.";
      body = "# automatic\n";
    };

    directory.source.path = "${directorySkill}";

    bundle.source.collection = "${skillBundle}";
  };

  harnesses = import ../../lib/ai/harnesses.nix {inherit lib;};

  selection = evalSkills {
    everywhere.source.collection = "${skillBundle}";
    claude-only = {
      source.collection = "${skillBundle}";
      harnesses.only = ["claude-code"];
    };
    not-claude = {
      source.collection = "${skillBundle}";
      harnesses.except = ["claude-code"];
    };
  };

  selections = {
    claude = lib.attrNames (harnesses.allowedFor "claude-code" selection);
    codex = lib.attrNames (harnesses.allowedFor "codex" selection);
    shared = lib.attrNames (harnesses.allowedForAll ["codex" "pi"] selection);
    sharedWithClaude = lib.attrNames (harnesses.allowedForAll ["claude-code" "codex"] selection);
  };

  place = readers:
    import ../../lib/ai/skill-placement.nix {inherit lib;} {
      skills = selection;
      inherit readers;
    };
  reader = globalDirectory: localDirectory: {
    inherit globalDirectory localDirectory;
    exclude = [];
  };
  readers = {
    claude-code = reader null "/claude";
    codex = reader "/shared" "/codex";
    pi = reader "/shared" "/pi" // {exclude = ["not-claude"];};
  };
  placement = place readers;
  placementNames = {
    global = lib.mapAttrs (_: lib.attrNames) placement.global;
    local = lib.mapAttrs (_: lib.attrNames) placement.local;
    inherit (placement) errors;
  };

  # The skills that a harness reads in both of its directories.
  twice =
    lib.mapAttrs (harness: entry:
      lib.optionals (entry.globalDirectory != null)
      (lib.intersectLists (lib.attrNames placement.global.${entry.globalDirectory}) (lib.attrNames placement.local.${harness})))
    readers;

  errorsFor = changes: (place (lib.recursiveUpdate readers changes)).errors;

  unknownHarness = builtins.tryEval (builtins.deepSeq (evalSkills {
      typo = {
        source.collection = "${skillBundle}";
        harnesses.only = ["claude"];
      };
    })
    true);

  # The whole tree that `tree` should produce. The renderers add `rendered`
  # to `automatic` and the Codex policy to `manual`. A directory skill is
  # linked unchanged, with its own Codex policy. The skills in `bundle` keep
  # their own names, and `excludes` removes `unwanted`.
  expected = pkgs.linkFarm "skill-tree-expected" {
    "manual/SKILL.md" = pkgs.writeText "SKILL.md" ''
      ---
      allowed-tools: ["Read"]
      description: "A fixture skill."
      disable-model-invocation: true
      name: "manual"
      user-invocable: true
      ---

      # manual
    '';

    "manual/agents/openai.yaml" = pkgs.writeText "openai.yaml" ''
      {"policy":{"allow_implicit_invocation":false}}
    '';

    "automatic/SKILL.md" = pkgs.writeText "SKILL.md" ''
      ---
      description: "A fixture skill."
      disable-model-invocation: false
      name: "automatic"
      rendered: true
      user-invocable: true
      ---

      # automatic
    '';

    "directory/SKILL.md" = "${directorySkill}/SKILL.md";

    "directory/agents/openai.yaml" = "${directorySkill}/agents/openai.yaml";

    "bundled/SKILL.md" = "${skillBundle}/bundled/SKILL.md";
  };
in {
  skill-tree-rendering = pkgs.runCommandLocal "skill-tree-rendering" {} ''
    diff --recursive --unified ${expected} ${tree}

    links=$(find ${tree}/*/ -type l)

    if [ -n "$links" ]; then
      echo "symlinks inside skill directories:" >&2
      echo "$links" >&2
      exit 1
    fi

    test ! -e ${plainTree}/manual/agents
    touch "$out"
  '';

  skill-tree-unmatched-exclusion = pkgs.testers.testBuildFailure' {
    drv = skillTree {
      inherit skills;
      excludes = ["missing"];
    };
    expectedBuilderLogEntries = ["skill exclusion missing matches no skill in the tree"];
  };

  skill-tree-path-name-mismatch = pkgs.testers.testBuildFailure' {
    drv = skillTree {
      skills = evalSkills {renamed.source.path = "${directorySkill}";};
    };
    expectedBuilderLogEntries = ["skill renamed: its SKILL.md gives the name 'directory'"];
  };

  skill-harness-selection =
    assert lib.assertMsg (selections
      == {
        claude = ["claude-only" "everywhere"];
        codex = ["everywhere" "not-claude"];
        shared = ["everywhere" "not-claude"];
        sharedWithClaude = ["everywhere"];
      }) "A skill's harnesses must decide which trees it reaches.";
    assert lib.assertMsg (!unknownHarness.success) "An unknown harness name must fail evaluation.";
      pkgs.runCommandLocal "skill-harness-selection" {} ''
        touch "$out"
      '';

  skill-placement =
    assert lib.assertMsg (placementNames
      == {
        global."/shared" = ["everywhere"];
        local = {
          claude-code = ["claude-only" "everywhere"];
          codex = ["not-claude"];
          pi = [];
        };
        errors = [];
      }) "The shared directory must contain the skills that all its readers are allowed, and each local directory the rest.";
    assert lib.assertMsg (lib.all (skills: skills == []) (lib.attrValues twice)) "No harness may read a skill in both of its directories.";
    assert lib.assertMsg (errorsFor {codex.localDirectory = null;}
      == ["codex has no local skill directory for these skills: not-claude."]) "A harness with local skills must have a local directory.";
    assert lib.assertMsg (errorsFor {pi.localDirectory = "/shared";}
      == ["/shared is both a global and a local skill directory."]) "A directory must not be both global and local.";
    assert lib.assertMsg (errorsFor {pi.localDirectory = "/codex";}
      == ["More than one harness uses /codex as its local skill directory."]) "Two harnesses must not share a local directory.";
    assert lib.assertMsg (errorsFor {pi.exclude = ["claude-only"];}
      == ["pi excludes the skill claude-only, which it is not allowed."]) "An exclusion must name a skill that the harness is allowed.";
    assert lib.assertMsg (errorsFor {claude = reader null "/other";}
      == ["claude is not a harness. Use one of: ${lib.concatStringsSep ", " harnesses.names}."]) "An unknown harness must be rejected.";
      pkgs.runCommandLocal "skill-placement" {} ''
        touch "$out"
      '';
}
