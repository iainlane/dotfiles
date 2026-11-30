{
  config,
  hostConfig,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.dotfiles.ai.exa;
  secretsFile = import ./secrets-file.nix {inherit hostConfig inputs;};
  exa = import ./server.nix {
    inherit pkgs;
    inherit (cfg) apiKeyFile;
  };
in {
  options.dotfiles.ai.exa.apiKeyFile = lib.mkOption {
    type = lib.types.str;
    default = config.sops.secrets.exa_api_key.path;
    defaultText = lib.literalExpression "config.sops.secrets.exa_api_key.path";
    description = "The file that contains the Exa API key.";
  };

  config = lib.mkIf (builtins.pathExists secretsFile) {
    sops.secrets.exa_api_key.sopsFile = secretsFile;

    dotfiles.ai = {
      mcpServers.exa = exa.server;
      mcpNativeServers.exa = exa.nativeServer;
    };
  };
}
