# The MCP servers that the host's features contribute, for the harnesses in
# Home Manager.
#
# A server's header secret is a key in a file in the host's directory of the
# secrets repository. This module declares a sops secret for each one whose
# file exists. A host without the file leaves out the servers that need it,
# as lib/sops.nix lets it evaluate before its secrets exist.
#
# Harness modules receive `mcpServersFor`, which gives the entries for one
# harness (see lib/ai/mcp-servers.nix), and `mcpSecretFile`, which gives the
# path of a secret, or null.
{
  config,
  hostConfig,
  hostInventory,
  lib,
  mcpServers,
  pkgs,
  secrets,
  ...
}: let
  mcp = import ../../lib/ai/mcp-servers.nix {inherit lib;};

  secretsPath = secret: "${hostConfig.name}/${secret.file}";
  available = secret: secrets.exists (secretsPath secret);
  mcpSecretFile = secret:
    if available secret
    then config.sops.secrets.${secret.key}.path
    else null;

  excludeFor = harness: (config.dotfiles.ai.harnesses.${harness} or {mcpServers.exclude = [];}).mcpServers.exclude;

  mcpServersFor = harness:
    mcp.forHarness {
      servers = mcpServers;
      inherit harness;
      exclude = excludeFor harness;
      hostExclusions = hostInventory.ai.mcpServers.exclude or {};
      secretFile = mcpSecretFile;
      inherit (pkgs) mkMcpRemoteServer;
    };
in {
  assertions =
    lib.mapAttrsToList (harness: entry: let
      unknown = mcp.unknownExclusions {
        servers = mcpServers;
        inherit harness;
        inherit (entry.mcpServers) exclude;
      };
    in {
      assertion = unknown == [];
      message = "dotfiles.ai.harnesses.${harness}.mcpServers.exclude lists servers that ${harness} does not receive: ${lib.concatStringsSep ", " unknown}";
    })
    config.dotfiles.ai.harnesses;

  sops.secrets =
    lib.listToAttrs (map (secret: lib.nameValuePair secret.key {sopsFile = secrets.path (secretsPath secret);})
      (lib.filter available (mcp.referencedSecrets mcpServers)));

  _module.args = {inherit mcpServersFor mcpSecretFile;};

  # Upstream `enableMcpIntegration` consumers, such as VS Code, read
  # programs.mcp directly.
  programs.mcp = {
    enable = true;
    servers = mcpServersFor "vscode";
  };
}
