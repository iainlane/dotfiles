{
  fetchurl,
  system,
  supportedSystems,
}: {
  hashFile,
  urlFor,
}: let
  inherit ((builtins.fromJSON (builtins.readFile hashFile))) version hashes;
  platforms = builtins.filter (system: builtins.hasAttr system hashes) supportedSystems;
in {
  inherit version platforms;
  src = fetchurl {
    url = urlFor version system;
    hash = hashes.${system};
  };
}
