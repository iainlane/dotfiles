{
  config,
  lib,
  ...
}: {
  options.dotfiles.zsh.functions = lib.mkOption {
    type = lib.types.attrsOf lib.types.path;
    default = {};
    description = "Functions for Zsh to autoload, keyed by name. Each file contains the body of its function.";
  };

  config.xdg.configFile = lib.mapAttrs' (name: source: lib.nameValuePair "zsh/functions/${name}" {inherit source;}) config.dotfiles.zsh.functions;
}
