# Turns the MCP servers of a system (see ./mcp-server-type.nix) into the
# entries that one harness receives.
{lib}: let
  harnesses = import ./harnesses.nix {inherit lib;};
in rec {
  # The servers that `harness` is allowed.
  allowedFor = harness: lib.filterAttrs (_: server: harnesses.permits server.harnesses harness);

  # The secret that a server's remote form sends in a header, or null.
  headerSecret = server:
    if server.remote != null && server.remote.auth ? header
    then server.remote.auth.header.secret
    else null;

  # Every secret that the servers' remote forms send.
  referencedSecrets = servers: lib.unique (lib.filter (secret: secret != null) (map headerSecret (lib.attrValues servers)));

  # The exclusions that match no server that `harness` is allowed.
  unknownExclusions = {
    servers,
    harness,
    exclude,
  }:
    lib.subtractLists (lib.attrNames (allowedFor harness servers)) exclude;

  # The entries for a harness that runs local commands and connects to remote
  # servers without authentication. A server's stdio form is used when it has
  # one. A remote server that needs a header secret runs through mcp-remote,
  # which reads the secret from the file that `secretFile` gives, and the
  # server is left out when that is null.
  forHarness = {
    servers,
    harness,
    exclude ? [],
    hostExclusions ? {},
    secretFile,
    mkMcpRemoteServer,
  }: let
    hostExclude = hostExclusions.${harness} or [];
    unknown = unknownExclusions {
      inherit servers harness;
      exclude = hostExclude;
    };

    secret = server: let
      reference = headerSecret server;
    in
      if reference == null
      then null
      else secretFile reference;

    fromRemote = name: server: let
      inherit (server.remote.auth) header;
      variable = lib.toUpper header.secret.key;
    in
      if !(server.remote.auth ? header)
      then {inherit (server.remote) url;}
      else
        assert lib.assertMsg (header.prefix == "") "The MCP server ${name} sends its secret after a prefix, which mcp-remote cannot add.";
          mkMcpRemoteServer {
            inherit name;
            inherit (server.remote) url;
            envFiles.${variable} = secret server;
            headerEnv.${header.name} = variable;
          };

    render = name: server:
      if server.stdio != null
      then server.stdio
      else if headerSecret server != null && secret server == null
      then null
      else fromRemote name server;
  in
    assert lib.assertMsg (unknown == []) "inventoryModule.ai.mcpServers.exclude.${harness} lists servers that ${harness} does not receive: ${lib.concatStringsSep ", " unknown}";
      lib.filterAttrs (_: entry: entry != null) (lib.mapAttrs render (removeAttrs (allowedFor harness servers) (hostExclude ++ exclude)));
}
