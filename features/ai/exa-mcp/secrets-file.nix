# The host's Exa secrets file. A host that has not been through
# `scripts/generate-user-secrets.bash` has no such file, and lib/sops.nix lets
# it evaluate without the secret, so the modules add nothing in that case.
{
  hostConfig,
  inputs,
}:
inputs.secrets + "/${hostConfig.name}/user-exa.yaml"
