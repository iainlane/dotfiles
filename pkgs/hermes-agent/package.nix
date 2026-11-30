{
  hermesSource,
  upstreamPackage,
}: let
  project = fromTOML (builtins.readFile (hermesSource + "/pyproject.toml"));
  release = builtins.match ".*__release_date__ = \"([^\"]+)\".*" (
    builtins.readFile (hermesSource + "/hermes_cli/__init__.py")
  );
  version =
    if project.project.version != "0.0.0"
    then project.project.version
    else if release != null
    then builtins.head release
    else throw "Hermes has a placeholder version and no declared release date";
in
  (upstreamPackage.override {inherit version;}).overrideAttrs (previous: {
    passthru =
      previous.passthru
      // {
        updateScript = null;
        maintenance = {
          source = "input";
          inputs = ["hermes-agent"];
        };
      };
  })
