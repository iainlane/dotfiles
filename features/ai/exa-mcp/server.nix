# Exa's stdio server and the native HTTP entry for the same endpoint, given
# the file that contains the API key.
{
  pkgs,
  apiKeyFile,
}: let
  inherit (import ../../../lib/ai/mcp-remote-servers.nix) exa;

  server = pkgs.mkMcpRemoteServer {
    name = "exa";
    inherit (exa) url;
    envFiles.EXA_API_KEY = apiKeyFile;
    headerEnv.${exa.token.header} = "EXA_API_KEY";
  };
in {
  inherit server;

  nativeServer = {
    inherit (exa) url;
    sourceCommand = server.command;
    headerFiles.${exa.token.header} = {
      file = apiKeyFile;
      prefix = "";
    };
  };
}
