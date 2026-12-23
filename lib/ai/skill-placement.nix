# Decides where each harness reads each skill from.
#
# A harness reads an optional global directory, which other harnesses can
# share, and an optional local directory of its own. A global directory
# contains the skills that every harness reading it is allowed. A harness's
# local directory contains the rest of the skills that it is allowed, so no
# harness reads a skill twice.
#
# `readers` maps a harness name to its `globalDirectory`, `localDirectory` and
# `exclude`. The result contains the skills for each global directory and for
# each harness's local directory, and the configuration errors.
{lib}: let
  harnesses = import ./harnesses.nix {inherit lib;};
in
  {
    skills,
    readers,
  }: let
    permitted = harness: harnesses.allowedFor harness skills;
    allowed = harness: removeAttrs (permitted harness) readers.${harness}.exclude;

    readersOf = directory: lib.attrNames (lib.filterAttrs (_: reader: reader.globalDirectory == directory) readers);

    globalDirectories = lib.unique (lib.filter (directory: directory != null) (lib.mapAttrsToList (_: reader: reader.globalDirectory) readers));

    global = lib.genAttrs globalDirectories (directory: lib.foldl' (tree: harness: lib.intersectAttrs (allowed harness) tree) skills (readersOf directory));

    local =
      lib.mapAttrs (harness: reader:
        if reader.globalDirectory == null
        then allowed harness
        else removeAttrs (allowed harness) (lib.attrNames global.${reader.globalDirectory}))
      readers;

    localDirectories = lib.filter (directory: directory != null) (lib.mapAttrsToList (_: reader: reader.localDirectory) readers);

    duplicates = list: lib.unique (lib.filter (item: lib.count (other: other == item) list > 1) list);

    errors =
      map (harness: "${harness} is not a harness. Use one of: ${lib.concatStringsSep ", " harnesses.names}.")
      (lib.subtractLists harnesses.names (lib.attrNames readers))
      ++ lib.concatLists (lib.mapAttrsToList (harness: reader:
          map (name: "${harness} excludes the skill ${name}, which it is not allowed.")
          (lib.subtractLists (lib.attrNames (permitted harness)) reader.exclude))
        readers)
      ++ lib.concatLists (lib.mapAttrsToList (harness: reader:
          lib.optional (reader.localDirectory == null && local.${harness} != {})
          "${harness} has no local skill directory for these skills: ${lib.concatStringsSep ", " (lib.attrNames local.${harness})}.")
        readers)
      ++ map (directory: "${directory} is both a global and a local skill directory.")
      (lib.intersectLists globalDirectories localDirectories)
      ++ map (directory: "More than one harness uses ${directory} as its local skill directory.")
      (duplicates localDirectories);
  in {
    inherit global local errors;
  }
