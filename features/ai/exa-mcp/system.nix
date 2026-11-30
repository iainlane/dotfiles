{
  hostConfig,
  inputs,
  lib,
  pkgs,
  ...
}: let
  secretsFile = import ./secrets-file.nix {inherit hostConfig inputs;};
  exa = import ./server.nix {
    inherit pkgs;
    # A system module cannot read the user's home-manager configuration, so
    # the path is written out here. It has to stay equal to
    # `sops.defaultSymlinkPath` in that configuration. No module in this
    # repository sets that option, so it keeps sops-nix's default of
    # `xdg.configHome` plus `sops-nix/secrets`.
    apiKeyFile = "${hostConfig.homeDirectory}/.config/sops-nix/secrets/exa_api_key";
  };
in {
  config = lib.mkIf (builtins.pathExists secretsFile) {
    dotfiles.ai.mcpServers.exa = exa.server;
  };
}
