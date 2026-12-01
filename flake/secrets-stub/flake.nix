# Passed in place of the private secrets repository with
# `--override-input secrets ./flake/secrets-stub`. lib/secrets.nix describes
# what modules read from it.
{
  outputs = _: {stub = true;};
}
