# The modules' access to the `secrets` input, which they receive as the
# `secrets` argument. Modules read the input only through it.
#
# The input is the private secrets repository, or the stub in
# `flake/secrets-stub`, which CI uses when it cannot read the repository. The
# stub has no files and exports only `stub = true`. Against the stub,
# `exists` and `hasKey` report every file and key as present, the sops
# modules turn off sops-nix's evaluation-time check of each file, and the
# Falcon module installs a fake sensor. A host's configuration then includes
# everything that depends on a secret, as if the host had all of its secrets.
{
  inputs,
  lib,
}: let
  inherit (inputs) secrets;

  stub = secrets.stub or false;

  path = relative: secrets + "/${relative}";

  exists = relative: stub || builtins.pathExists (path relative);
in {
  inherit exists path stub;

  # Whether the sops file has the top-level key. sops leaves keys in plain
  # text and writes each top-level key at the start of a line.
  hasKey = relative: key:
    stub
    || exists relative
    && lib.any (lib.hasPrefix "${key}:") (lib.splitString "\n" (builtins.readFile (path relative)));

  inherit (secrets) packages;
}
