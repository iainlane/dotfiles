{
  lib,
  pkgs,
}: let
  fixturesDirectory = ./fixtures;
  fixtureNames = builtins.attrNames (
    lib.filterAttrs (_: type: type == "directory")
    (builtins.readDir fixturesDirectory)
  );
  fixtureDirectory = name: fixturesDirectory + "/${name}";

  loadFixture = environmentFor: name: let
    directory = fixtureDirectory name;
    case = builtins.fromJSON (builtins.readFile (directory + "/case.json"));
    isLocal = builtins.pathExists (directory + "/repository");
    resolveRevision = value:
      if value == "@baseRevision@"
      then case.repository.revision
      else value;
    verification =
      map (check:
        if isLocal
        then check
        else check // {command = map resolveRevision check.command;})
      case.verification;
    calibration =
      map (candidate:
        candidate
        // {
          repository =
            candidate.repository
            // {revision = resolveRevision candidate.repository.revision;};
          response = directory + "/${candidate.response}";
        })
      case.calibration;
    declared =
      ["case.json" "task.txt" "repository"]
      ++ map (candidate: candidate.response) case.calibration;
    path = builtins.path {
      name = "prompt-conformance-fixture-${name}";
      path = directory;
      filter = file: _type: !(builtins.elem (baseNameOf file) declared);
    };
  in
    assert lib.assertMsg (isLocal == (case.repository.url == "")) "fixture ${name} must specify an empty repository URL for a local snapshot";
      case
      // {
        inherit name path calibration verification;
        comparisonRevision = case.comparisonRevision or case.repository.revision;
        environmentPath = environmentFor case.environment;
        task = directory + "/task.txt";
      };

  repositoryFor = name: let
    source = fixtureDirectory name + "/repository";
  in
    if builtins.pathExists source
    then
      pkgs.runCommandLocal "prompt-conformance-repository-${name}" {
        nativeBuildInputs = [pkgs.gitMinimal pkgs.jq];
      } ''
        bash ${./build-fixture-repository.bash} ${source} "$out"
      ''
    else null;
  repositories = lib.filterAttrs (_: repository: repository != null) (lib.genAttrs fixtureNames repositoryFor);

  rawManifest = environmentFor:
    pkgs.writeText "prompt-conformance-fixtures.json"
    (builtins.toJSON (map (loadFixture environmentFor) fixtureNames));
  materialisedManifest = environmentFor:
    pkgs.runCommandLocal "prompt-conformance-materialised-fixtures.json" {
      nativeBuildInputs = [pkgs.jq];
    } ''
      cp ${rawManifest environmentFor} fixtures.json
      ${lib.concatStringsSep "\n" (lib.mapAttrsToList (name: repository: ''
          jq --arg name ${lib.escapeShellArg name} \
            --arg url "${repository}/repo.git" \
            --slurpfile refs "${repository}/revisions.json" \
            --from-file ${./resolve-fixture-repository.jq} fixtures.json >next.json
          mv next.json fixtures.json
        '')
        repositories)}
      cp fixtures.json "$out"
    '';
in {
  inherit materialisedManifest rawManifest;
  catalogue = pkgs.writeText "prompt-conformance-catalogue.json" (builtins.toJSON {
    event = "TestCatalogue";
    tests =
      map (name: let
        fixture = loadFixture (_: "") name;
      in {
        inherit (fixture) name description kind use category tags;
      })
      fixtureNames;
  });
}
